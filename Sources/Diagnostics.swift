import AppKit
import CoreAudio
import Foundation
import OSLog

let logSubsystem = "io.github.flexsub"
let log = Logger(subsystem: logSubsystem, category: "app")

/// System audio capture permission (TCC "kTCCServiceAudioCapture").
/// There is no public API for its state; like other open-source capture tools we
/// look up the TCC calls at runtime and fall back to "unknown" if they are missing.
enum CapturePermission {
    enum State: String { case granted, denied, unknown }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static var state: State {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(sym, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Shows the system prompt if the user hasn't decided yet. Calls back on the main queue.
    static func request(_ done: @escaping (Bool) -> Void) {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { DispatchQueue.main.async { done(true) }; return }
        unsafeBitCast(sym, to: Request.self)(service, nil) { ok in DispatchQueue.main.async { done(ok) } }
    }

    static func openSettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }
}

/// Plain-text report for bug reports. Contains no serial numbers or personal data.
enum Diagnostics {
    static func report(controller c: Controller) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        var lines = [
            "FlexSub \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(hardwareModel())",
            "Status: \(c.statusText)",
            "Sub running: \(c.subActive)",
            "Capture permission: \(CapturePermission.state.rawValue)",
            "Speaker USB devices: " + BoseInventory.devices().map { String(format: "%04x", $0.productID) }.joined(separator: ", "),
            "Speaker audio device: \(CA.boseUSB() != nil ? "present" : "absent")",
            "Default output: \(CA.string(CA.defaultOutput(), kAudioObjectPropertyName) ?? "?")",
            String(format: "Delays: MacBook +%.1f ms, sub +%.1f ms", c.macDelayMs, c.boseDelayMs),
        ]
        if let data = try? JSONEncoder().encode(c.settings), let json = String(data: data, encoding: .utf8) {
            lines.append("Settings: \(json)")
        }
        lines.append("")
        lines.append("Recent log:")
        lines.append(contentsOf: recentLog())
        return lines.joined(separator: "\n")
    }

    private static func recentLog() -> [String] {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let since = store.position(date: Date().addingTimeInterval(-3600))
            let df = DateFormatter(); df.dateFormat = "HH:mm:ss"
            let entries = try store.getEntries(at: since, matching: NSPredicate(format: "subsystem == %@", logSubsystem))
            return entries.compactMap { $0 as? OSLogEntryLog }.suffix(200)
                .map { "\(df.string(from: $0.date)) [\(level($0.level))] \($0.composedMessage)" }
        } catch {
            return ["(log unavailable: \(error.localizedDescription))"]
        }
    }

    private static func level(_ l: OSLogEntryLog.Level) -> String {
        switch l {
        case .error, .fault: return "error"
        case .notice: return "notice"
        case .debug: return "debug"
        default: return "info"
        }
    }

    private static func hardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        return String(cString: buf)
    }
}
