import AppKit
import CoreAudio
import Foundation
import ServiceManagement

/// Meter levels live in their own object so 10 Hz updates redraw only the meters.
final class Meters: ObservableObject {
    @Published private(set) var inDb = -60.0
    @Published private(set) var subDb = -60.0
    func set(_ i: Double, _ s: Double) {
        // Skip redraws for changes too small to see.
        if abs(i - inDb) >= 0.5 { inDb = i }
        if abs(s - subDb) >= 0.5 { subDb = s }
    }
}

/// One line shown under the header: the most important thing the user should know or do.
struct Notice: Equatable {
    enum Kind { case info, warning, error }
    enum Action: Equatable { case openPrivacy, retry, retryEngine, useUSB }
    let kind: Kind, text: String, action: Action?
}

/// Owns the whole app state. Everything here runs on the main queue; blocking
/// device work runs on `worker`.
///
/// Rule: with no speaker connected the app is idle. No tap, no muting, and the
/// Mac's own audio path is untouched.
final class Controller: ObservableObject {
    enum Status: Equatable {
        case disconnected
        case switching(String)
        case normalMode         // connected, kept in normal mode (manual hold or auto off)
        case ready              // speaker in USB audio mode
        case failed(String)
    }

    @Published var settings: Settings { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }
    @Published private(set) var status: Status = .disconnected
    @Published private(set) var subActive = false
    @Published private(set) var engineError: String?
    @Published private(set) var outputElsewhere = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var message: Notice?          // short-lived, e.g. a failed preference change
    @Published var test: TestSignal = .off { didSet { session?.dsp.test = test } }
    @Published var bypass = false { didSet { session?.dsp.bypass = bypass } }
    let meters = Meters()
    @Published private(set) var macDelayMs = 0.0
    @Published private(set) var boseDelayMs = 0.0
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled

    private let worker = DispatchQueue(label: "flexsub.device", qos: .userInitiated)
    private var busy = false
    private var hold = false                // don't auto-switch until the next plug-in
    private var faultRegistryID: UInt64?    // failed activation: wait for a replug or Retry
    private var watcher: BoseUSBWatcher?
    private let systemListeners = AudioListeners()
    private let sessionListeners = AudioListeners()
    private var session: SubSession?
    private var permissionAsked = false
    private var permissionTimer: Timer?
    // Following the MacBook volume: the sub signal gets (MacBook dB - reference dB),
    // capped at +3.5 dB above the reference. The speaker's own volume is never written.
    private let followMaxDb = 3.5
    private var followApply: (() -> Void)?
    private var debounce: DispatchWorkItem?
    private var restartItem: DispatchWorkItem?
    private var messageItem: DispatchWorkItem?
    private var meterTimer: Timer?
    var metersVisible = false { didSet { updateMeterTimer() } }

    init() {
        settings = Settings.load()
        settings.enabled = true   // replaced in the UI by the momentary "Hold to compare"
        watcher = BoseUSBWatcher { [weak self] in self?.scheduleReconcile() }
        systemListeners.add(systemObject, kAudioHardwarePropertyDevices) { [weak self] in self?.scheduleReconcile() }
        systemListeners.add(systemObject, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.routeAudio() }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            log.notice("Sleep: stopping the session")
            self?.stopSession()
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Audio devices are rebuilt across sleep; start again once they settle.
            log.notice("Wake: reconnecting")
            self?.stopSession()
            self?.scheduleReconcile(delay: 1.5)
        }
        log.notice("Started")
        reconcile()
    }

    // MARK: Status for the UI

    var statusText: String {
        switch status {
        case .disconnected: return "Speaker not connected"
        case .switching(let m): return m
        case .normalMode: return "Speaker in normal mode"
        case .ready:
            switch settings.mode {
            case .sub: return subActive ? "Subwoofer on" : "Speaker ready"
            case .bose: return subActive ? "Playing on the speaker" : "Speaker ready"
            case .mac: return "MacBook speakers only"
            }
        case .failed: return "Couldn't connect"
        }
    }

    /// Problems and tips while the speaker is ready. Other states have their own page in the panel.
    var notice: Notice? {
        guard status == .ready else { return nil }
        if permissionDenied {
            return Notice(kind: .error, text: "FlexSub needs System Audio Recording permission to split the sound.", action: .openPrivacy)
        }
        if let e = engineError { return Notice(kind: .error, text: "Subwoofer couldn't start: \(e)", action: .retryEngine) }
        if let m = message { return m }
        if outputElsewhere {
            return Notice(kind: .info, text: "Sound is going to another output. FlexSub resumes when you switch back to the MacBook speakers.", action: nil)
        }
        if subActive && settings.mode == .sub && settings.delayMs == 0 {
            return Notice(kind: .info, text: "Tip: play the Click test and move Alignment until you hear a single click.", action: nil)
        }
        return nil
    }

    func perform(_ action: Notice.Action) {
        switch action {
        case .openPrivacy: CapturePermission.openSettings()
        case .retry, .useUSB: resume()
        case .retryEngine: engineError = nil; routeAudio()
        }
    }

    // MARK: Device state

    private func scheduleReconcile(delay: TimeInterval = 0.4) {
        debounce?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.reconcile() }
        debounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func reconcile() {
        guard !busy else { return }
        let devices = BoseInventory.devices()
        guard let device = devices.first else {
            // Speaker gone: back to the Mac's own audio path.
            if status != .disconnected { log.notice("Speaker disconnected") }
            hold = false; faultRegistryID = nil; engineError = nil
            // Stopping the session removes the tap, which unmutes the Mac; macOS
            // itself moves the default output off a device that disappeared.
            stopSession()
            status = .disconnected
            return
        }
        guard devices.count == 1 else {
            stopSession(); status = .failed("More than one speaker is connected. Connect only one."); return
        }
        if let f = faultRegistryID, f == device.registryID { return }   // keep showing the failure
        faultRegistryID = nil

        if device.productID == 0x40fa, CA.boseUSB() != nil {
            if status != .ready { log.notice("Speaker ready in USB audio mode") }
            status = .ready
            routeAudio()
            return
        }
        stopSession()
        if hold || !settings.autoUSB { status = .normalMode; return }
        activate()
    }

    private func activate() {
        busy = true
        status = .switching("Checking the speaker…")
        log.notice("Activating USB audio")
        worker.async { [weak self] in
            var failure: String?
            do {
                try BoseUSB.activate { msg in DispatchQueue.main.async { self?.status = .switching(msg) } }
            } catch { failure = String(describing: error) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let failure {
                    log.error("Activation failed: \(failure, privacy: .public)")
                    self.faultRegistryID = BoseInventory.devices().first?.registryID
                    self.status = BoseInventory.devices().isEmpty ? .disconnected : .failed(failure)
                } else {
                    self.reconcile()
                }
            }
        }
    }

    /// User action: keep the speaker in normal mode until it is unplugged or resumed.
    func returnToNormal() {
        guard !busy else { return }
        hold = true; busy = true
        stopSession()
        if let speakers = CA.builtInSpeakers() { CA.setDefaultOutput(speakers) }
        status = .switching("Returning to normal mode…")
        worker.async { [weak self] in
            var failure: String?
            do { try BoseUSB.returnToNormal() } catch { failure = String(describing: error) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let failure { log.error("Return to normal failed: \(failure, privacy: .public)") }
                self.status = failure.map { .failed($0) } ?? (BoseInventory.devices().isEmpty ? .disconnected : .normalMode)
            }
        }
    }

    /// User action: switch to USB audio now (also "Try Again" after a failure).
    func resume() {
        hold = false; faultRegistryID = nil
        reconcile()
    }

    /// Called on quit: leave the speaker in its normal mode and the Mac on its own speakers.
    func shutdown() {
        stopSession()
        if let bose = CA.boseUSB(), CA.defaultOutput() == bose, let speakers = CA.builtInSpeakers() {
            CA.setDefaultOutput(speakers)
        }
        if BoseInventory.devices().first?.productID == 0x40fa {
            do { try BoseUSB.returnToNormal() } catch { log.error("Quit: return to normal failed: \(String(describing: error), privacy: .public)") }
        }
    }

    // MARK: Routing

    /// Applies the selected mode while the speaker is ready; otherwise keeps the Mac untouched.
    private func routeAudio() {
        guard status == .ready, let bose = CA.boseUSB(), let speakers = CA.builtInSpeakers() else {
            stopSession(); outputElsewhere = false; return
        }
        // Devices can be re-created (replug, sleep); never keep a session on stale IDs.
        if let s = session, s.speakers != speakers || s.bose != bose { stopSession() }
        switch settings.mode {
        case .mac:
            stopSession(); outputElsewhere = false; CA.setDefaultOutput(speakers)
        case .sub, .bose:
            // Both modes run through the engine with the MacBook speakers as the system
            // output, so the volume keys keep working. Only run while the Mac plays to its
            // own speakers; if the user picks another output (AirPods, a display…), step aside.
            if CA.defaultOutput() == bose { CA.setDefaultOutput(speakers) }
            if CA.defaultOutput() == speakers {
                outputElsewhere = false
                startSession(speakers: speakers, bose: bose)
            } else {
                stopSession(); outputElsewhere = true
            }
        }
    }

    private func startSession(speakers: AudioObjectID, bose: AudioObjectID) {
        guard session == nil, engineError == nil else { return }
        // Without capture permission the tap would mute the Mac and deliver silence.
        switch CapturePermission.state {
        case .denied:
            setPermissionDenied(true); return
        case .unknown where !permissionAsked:
            permissionAsked = true
            CapturePermission.request { [weak self] ok in
                log.notice("Capture permission answered: \(ok)")
                self?.setPermissionDenied(!ok)
                if ok { self?.routeAudio() }
            }
            return
        default:
            setPermissionDenied(false)
        }
        do {
            let s = try SubSession(speakers: speakers, bose: bose, settings: settings)
            s.dsp.test = test; s.dsp.bypass = bypass
            session = s; subActive = true
            macDelayMs = s.dsp.macDelayMs; boseDelayMs = s.dsp.boseDelayMs
            watchVolume(speakers: speakers)
            watchDevices(speakers: speakers, bose: bose)
        } catch {
            log.error("Session failed: \(String(describing: error), privacy: .public)")
            engineError = String(describing: error)
        }
    }

    private func stopSession() {
        sessionListeners.clear(); followApply = nil
        restartItem?.cancel(); restartItem = nil
        if let s = session { s.stop(); session = nil; log.notice("Session stopped") }
        if subActive { subActive = false }
        if test != .off { test = .off }
    }

    /// Restarts on sample-rate changes or when a device dies under us.
    private func watchDevices(speakers: AudioObjectID, bose: AudioObjectID) {
        for dev in [speakers, bose] {
            sessionListeners.add(dev, kAudioDevicePropertyNominalSampleRate) { [weak self] in self?.scheduleRestart("sample rate changed") }
            sessionListeners.add(dev, kAudioDevicePropertyDeviceIsAlive) { [weak self] in
                if !CA.isAlive(dev) { self?.scheduleRestart("device went away") }
            }
        }
    }

    private func scheduleRestart(_ reason: String) {
        log.notice("Restarting session: \(reason, privacy: .public)")
        restartItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopSession()
            self.engineError = nil
            self.scheduleReconcile(delay: 0)
        }
        restartItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func setPermissionDenied(_ denied: Bool) {
        guard denied != permissionDenied else { return }
        permissionDenied = denied
        permissionTimer?.invalidate(); permissionTimer = nil
        guard denied else { return }
        log.error("System audio recording permission denied")
        // Pick up the change as soon as the user allows it in System Settings.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, CapturePermission.state != .denied else { return }
            self.setPermissionDenied(false)
            self.routeAudio()
        }
    }

    // MARK: Volume following

    /// The sub level follows the MacBook volume relative to the saved reference level.
    private func watchVolume(speakers: AudioObjectID) {
        if settings.refMacDb == nil { saveReferenceVolume() }
        let apply = { [weak self] in
            guard let self, let s = self.session else { return }
            guard let db = CA.volumeDb(speakers) else { s.dsp.followGain = 0; s.dsp.volumeGain = 0; return }   // muted
            s.dsp.volumeGain = pow(10, min(db, 0) / 20)
            let rel = min(db - (self.settings.refMacDb ?? db), self.followMaxDb)
            s.dsp.followGain = pow(10, rel / 20)
        }
        let out = kAudioObjectPropertyScopeOutput
        for el: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            sessionListeners.add(speakers, kAudioDevicePropertyVolumeScalar, scope: out, element: el, apply)
            sessionListeners.add(speakers, kAudioDevicePropertyMute, scope: out, element: el, apply)
        }
        followApply = apply
        apply()
    }

    /// Saves the current MacBook volume as the reference: at this level the sub plays at the set level.
    func saveReferenceVolume() {
        guard let speakers = CA.builtInSpeakers() else { return }
        guard let db = CA.volumeDb(speakers) else { flash("Unmute the Mac before setting the reference volume."); return }
        settings.refMacDb = db
        settings.refMac = Double(CA.volumeScalar(speakers) ?? 0)
        followApply?()
    }

    // MARK: Settings

    private func settingsChanged(from old: Settings) {
        settings.save()
        session?.dsp.post(settings)
        if let s = session {   // delays settle on the IO thread; show the new values shortly after
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.macDelayMs = s.dsp.macDelayMs; self?.boseDelayMs = s.dsp.boseDelayMs
            }
        }
        if settings.followVolume != old.followVolume || settings.refMacDb != old.refMacDb { followApply?() }
        if settings.mode != old.mode { test = .off; bypass = false; routeAudio() }
        if settings.autoUSB && !old.autoUSB { resume() }
    }

    func nudgeDelay(_ ms: Double) { settings.delayMs = min(max(settings.delayMs + ms, -80), 80) }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            log.error("Launch at login: \(error.localizedDescription, privacy: .public)")
            flash("Couldn't change Launch at Login: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func copyDiagnostics() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(Diagnostics.report(controller: self), forType: .string)
        flash("Diagnostics copied. Paste them into a GitHub issue.", kind: .info)
    }

    private func flash(_ text: String, kind: Notice.Kind = .warning) {
        message = Notice(kind: kind, text: text, action: nil)
        messageItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.message = nil }
        messageItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: item)
    }

    // MARK: Meters (only while the panel is open)

    private func updateMeterTimer() {
        meterTimer?.invalidate(); meterTimer = nil
        guard metersVisible else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard let s = self.session else { self.meters.set(-60, -60); return }
            let toDb: (Float) -> Double = { $0 > 0 ? max(-60, Double(20 * log10($0))) : -60 }
            self.meters.set(max(toDb(s.dsp.inPeak), self.meters.inDb - 3), max(toDb(s.dsp.subPeak), self.meters.subDb - 3))
            s.dsp.inPeak = 0; s.dsp.subPeak = 0
        }
        RunLoop.main.add(t, forMode: .common)
        meterTimer = t
    }
}
