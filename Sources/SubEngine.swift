import CoreAudio
import Foundation

// MARK: - DSP building blocks (real-time safe: no allocation, no locks held)

struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1 = 0.0, z2 = 0.0
    @inline(__always) mutating func run(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
    mutating func set(lowpass: Bool, f: Double, fs: Double, q: Double = 0.70710678) {
        let w = 2 * Double.pi * f / fs, c = cos(w), al = sin(w) / (2 * q), a0 = 1 + al
        if lowpass { b0 = (1 - c) / 2; b1 = 1 - c; b2 = (1 - c) / 2 }
        else { b0 = (1 + c) / 2; b1 = -(1 + c); b2 = (1 + c) / 2 }
        b0 /= a0; b1 /= a0; b2 /= a0; a1 = -2 * c / a0; a2 = (1 - al) / a0
    }
}

final class DelayLine {
    let size: Int, buf: UnsafeMutablePointer<Float>
    var w = 0
    init(seconds: Double, fs: Double) {
        size = Int(seconds * fs); buf = .allocate(capacity: size); buf.initialize(repeating: 0, count: size)
    }
    deinit { buf.deallocate() }
    @inline(__always) func process(_ x: Float, delay: Int) -> Float {
        buf[w] = x
        var r = w - delay; if r < 0 { r += size }
        w += 1; if w == size { w = 0 }
        return buf[r]
    }
}

enum TestSignal: Int { case off = 0, click = 1, kick = 2 }

// MARK: - DSP engine

final class SubDSP {
    let fs: Double, macChannels: Int, autoDelay: Int
    // Linkwitz-Riley 24 dB/oct low-pass = two cascaded Butterworth stages.
    private var lp1 = Biquad(), lp2 = Biquad(), hp = Biquad()
    private var gain = 1.0, macGain: Float = 1, speakerGain = 1.0, enabled = true, followVolume = true
    private var mode: OutputMode = .sub
    private(set) var macDelay = 0, boseDelay = 0
    private let dL: DelayLine, dR: DelayLine, dBL: DelayLine, dBR: DelayLine
    private var lock = os_unfair_lock(), pending: Settings? = nil
    // Written by the main thread; plain stores are fine for these scalars.
    var test: TestSignal = .off { didSet { testN = 0 } }
    /// Linear gain from MacBook volume following (1 at the saved reference level).
    var followGain = 1.0
    /// The MacBook volume as a linear gain (0 when muted); used in Speaker Only mode.
    var volumeGain = 1.0
    /// Momentary A/B: silence the sub while held.
    var bypass = false
    private var testN = 0, testPhase = 0.0
    // Gains glide to their targets (~30 ms) so mode switches and level changes never jump.
    private let glide: Double
    private var curSub = 0.0, curMac = 0.0, curSpk = 0.0
    // Peak meters, read and reset by the main thread.
    var inPeak: Float = 0, subPeak: Float = 0

    init(fs: Double, macChannels: Int, autoDelay: Int, settings: Settings) {
        self.fs = fs; self.macChannels = macChannels; self.autoDelay = autoDelay
        glide = 1 - exp(-1 / (0.03 * fs))
        dL = DelayLine(seconds: 1, fs: fs); dR = DelayLine(seconds: 1, fs: fs)
        dBL = DelayLine(seconds: 1, fs: fs); dBR = DelayLine(seconds: 1, fs: fs)
        configure(settings)
    }

    private func configure(_ s: Settings) {
        lp1.set(lowpass: true, f: s.freq, fs: fs); lp2.set(lowpass: true, f: s.freq, fs: fs)
        hp.set(lowpass: false, f: s.hpf, fs: fs)
        gain = pow(10, s.gainDb / 20) * (s.invert ? -1 : 1); enabled = s.enabled
        macGain = Float(pow(10, s.macGainDb / 20)); followVolume = s.followVolume
        speakerGain = pow(10, s.speakerGainDb / 20); mode = s.mode
        let total = autoDelay + Int((s.delayMs * fs / 1000).rounded()), limit = dL.size - 1
        macDelay = min(max(total, 0), limit); boseDelay = min(max(-total, 0), limit)
    }

    func post(_ s: Settings) { os_unfair_lock_lock(&lock); pending = s; os_unfair_lock_unlock(&lock) }

    var macDelayMs: Double { Double(macDelay) * 1000 / fs }
    var boseDelayMs: Double { Double(boseDelay) * 1000 / fs }

    /// Sharp click sent unfiltered to both speakers: misalignment is heard as a double click.
    @inline(__always) private func clickSample() -> Float {
        let n = testN % Int(0.5 * fs); testN += 1
        let t = Double(n) / fs
        guard t < 0.004 else { return 0 }
        return Float(sin(2 * Double.pi * 2500 * t) * exp(-t * 1500) * 0.8)
    }

    /// Kick drum: click (MacBook) + pitched body (mostly the sub), every 0.6 s.
    @inline(__always) private func kickSample() -> Float {
        let n = testN % Int(0.6 * fs); testN += 1
        if n == 0 { testPhase = 0 }
        let t = Double(n) / fs
        guard t < 0.3 else { return 0 }
        testPhase += 2 * Double.pi * (45 + 140 * exp(-t * 35)) / fs
        return Float(sin(testPhase) * exp(-t * 10) * 0.7 + sin(2 * Double.pi * 3500 * t) * exp(-t * 1200) * 0.6)
    }

    @inline(__always) private func clip(_ x: Float) -> Float { max(-1, min(1, x)) }

    func process(_ input: UnsafeMutableAudioBufferListPointer, _ output: UnsafeMutableAudioBufferListPointer) {
        if os_unfair_lock_trylock(&lock) {
            if let p = pending { pending = nil; os_unfair_lock_unlock(&lock); configure(p) }
            else { os_unfair_lock_unlock(&lock) }
        }
        guard let first = output.first, first.mNumberChannels > 0 else { return }
        let frames = Int(first.mDataByteSize) / (4 * Int(first.mNumberChannels))

        // Tap L/R: one interleaved stereo buffer or two mono buffers.
        var lp: UnsafeMutablePointer<Float>? = nil, rp: UnsafeMutablePointer<Float>? = nil
        var lStride = 1, rStride = 1, rOff = 0, inFrames = 0
        if let b0 = input.first, let p = b0.mData?.assumingMemoryBound(to: Float.self), b0.mNumberChannels > 0 {
            let ch = Int(b0.mNumberChannels); inFrames = Int(b0.mDataByteSize) / (4 * ch)
            lp = p; lStride = ch
            if ch >= 2 { rp = p; rStride = ch; rOff = 1 }
            else if input.count > 1, let p2 = input[1].mData?.assumingMemoryBound(to: Float.self) { rp = p2 }
            else { rp = p }
        }

        // Targets for this buffer. The MacBook speakers apply the system volume themselves.
        // The speaker's own volume is never written (its USB volume control is unreliable):
        // Subwoofer mode follows the Mac volume relative to the reference, Speaker Only applies
        // the Mac volume directly, both as digital gain.
        let sub = mode == .sub
        let tSub = sub && enabled && !bypass ? gain * (followVolume ? followGain : 1) : 0
        let tMac = sub ? Double(macGain) : 0
        let tSpk = mode == .bose ? speakerGain * volumeGain : 0
        let test = sub ? self.test : .off, k = glide
        var ip: Float = 0, sp: Float = 0
        for i in 0..<frames {
            var l: Float = 0, r: Float = 0
            if i < inFrames, let a = lp, let b = rp { l = a[i * lStride]; r = b[i * rStride + rOff] }
            ip = max(ip, abs(l), abs(r))
            var click: Float = 0
            switch test {
            case .kick: let kk = kickSample(); l += kk; r += kk
            case .click: click = clickSample()
            case .off: break
            }
            curSub += (tSub - curSub) * k; curMac += (tMac - curMac) * k; curSpk += (tSpk - curSpk) * k
            let low = Float(max(-1, min(1, lp2.run(lp1.run(hp.run(Double(l + r) * 0.5))) * curSub)))
            let m = Float(curMac), g = Float(curSpk)
            // Hard limits so no level setting can send overs to either speaker.
            let ml = dL.process(clip(l * m + click), delay: macDelay)
            let mr = dR.process(clip(r * m + click), delay: macDelay)
            let bl = dBL.process(clip(low + l * g + click), delay: boseDelay)
            let br = dBR.process(clip(low + r * g + click), delay: boseDelay)
            sp = max(sp, abs(bl), abs(br))

            // Output streams follow sub-device order: MacBook channels first, then the speaker.
            var chIndex = 0
            for buf in output {
                let ch = Int(buf.mNumberChannels)
                if let p = buf.mData?.assumingMemoryBound(to: Float.self) {
                    for c in 0..<ch {
                        let g = chIndex + c
                        p[i * ch + c] = g < macChannels ? (g % 2 == 0 ? ml : mr) : ((g - macChannels) % 2 == 0 ? bl : br)
                    }
                }
                chIndex += ch
            }
        }
        inPeak = max(inPeak, ip); subPeak = max(subPeak, sp)
    }
}

// MARK: - Audio session: muted system tap -> aggregate(MacBook + sub) -> DSP

struct EngineError: Error, CustomStringConvertible {
    let description: String
    init(_ msg: String, _ status: OSStatus = 0) { description = status == 0 ? msg : "\(msg) (\(status))" }
}

final class SubSession {
    let dsp: SubDSP
    let speakers: AudioObjectID, bose: AudioObjectID
    private var tapID = AudioObjectID(0), aggID = AudioObjectID(0)
    private var procID: AudioDeviceIOProcID?

    init(speakers: AudioObjectID, bose: AudioObjectID, settings: Settings) throws {
        guard let speakersUID = CA.string(speakers, kAudioDevicePropertyDeviceUID),
              let boseUID = CA.string(bose, kAudioDevicePropertyDeviceUID) else { throw EngineError("couldn't read the audio device IDs") }
        guard let me = CA.ownProcessObject() else { throw EngineError("couldn't find this app's audio process") }
        self.speakers = speakers; self.bose = bose

        // Capture everything except this app; the original is muted because this
        // session plays it back itself (delayed to line up with Bose).
        let tap = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
        tap.name = "FlexSub Tap"; tap.isPrivate = true; tap.muteBehavior = .mutedWhenTapped
        var st = AudioHardwareCreateProcessTap(tap, &tapID)
        guard st == noErr else { throw EngineError("couldn't start system audio capture", st) }

        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "FlexSub",
            kAudioAggregateDeviceUIDKey: "io.github.flexsub.aggregate." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: speakersUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: speakersUID, kAudioSubDeviceDriftCompensationKey: false],
                [kAudioSubDeviceUIDKey: boseUID, kAudioSubDeviceDriftCompensationKey: true],
            ],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: tap.uuid.uuidString]],
        ]
        st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggID)
        guard st == noErr else { AudioHardwareDestroyProcessTap(tapID); throw EngineError("couldn't create the combined audio device", st) }

        var frames: UInt32 = 128
        var fa = addr(kAudioDevicePropertyBufferFrameSize)
        if AudioObjectSetPropertyData(aggID, &fa, 0, nil, 4, &frames) != noErr { log.notice("Buffer size 128 refused; using the default") }
        var rate = Float64(48000); var rsize = UInt32(8); var ra = addr(kAudioDevicePropertyNominalSampleRate)
        if AudioObjectGetPropertyData(aggID, &ra, 0, nil, &rsize, &rate) != noErr || rate < 8000 { rate = 48000 }

        let dsp = SubDSP(fs: rate, macChannels: CA.outputChannels(speakers),
                         autoDelay: CA.outputLatency(bose) - CA.outputLatency(speakers), settings: settings)
        self.dsp = dsp
        st = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { _, inData, _, outData, _ in
            dsp.process(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData)),
                        UnsafeMutableAudioBufferListPointer(outData))
        }
        guard st == noErr else { stop(); throw EngineError("couldn't create the audio callback", st) }
        st = AudioDeviceStart(aggID, procID)
        guard st == noErr else { stop(); throw EngineError("couldn't start audio", st) }
        log.notice("Session started at \(Int(rate)) Hz, auto delay \(dsp.autoDelay) frames")
    }

    func stop() {
        if let p = procID { AudioDeviceStop(aggID, p); AudioDeviceDestroyIOProcID(aggID, p); procID = nil }
        if aggID != 0 { AudioHardwareDestroyAggregateDevice(aggID); aggID = 0 }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID); tapID = 0 }
    }

    deinit { stop() }
}
