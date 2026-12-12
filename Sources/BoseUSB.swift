import Foundation
import IOKit

// USB-mode handling for the Bose SoundLink Flex, 1st gen (fw "minnow" / "Main 1.0.20.").
// The device commands live in the bundled helpers from bose-usb-bridge (MIT),
// unchanged; this file only reproduces that project's activation sequence.

struct BoseUSBDevice: Equatable {
    let productID: Int      // 0x40fe normal mode, 0x40fa USB audio mode
    let registryID: UInt64
}

enum BoseInventory {
    static func devices() -> [BoseUSBDevice] {
        // Walk the full registry: the device can be briefly absent from ordinary
        // matching while its audio interface is unpublished.
        var iterator: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane,
                                       IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [BoseUSBDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard IOObjectConformsTo(service, "IOUSBHostDevice") != 0 else { continue }
            func number(_ key: String) -> Int {
                (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? NSNumber)?.intValue ?? -1
            }
            let pid = number("idProduct")
            guard number("idVendor") == 0x05a7, pid == 0x40fe || pid == 0x40fa else { continue }
            var rid: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &rid)
            found.append(BoseUSBDevice(productID: pid, registryID: rid))
        }
        return found
    }
}

/// Calls `changed` on the main queue when a Bose USB device appears or goes away.
final class BoseUSBWatcher {
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private let changed: () -> Void

    init(changed: @escaping () -> Void) {
        self.changed = changed
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let callback: IOServiceMatchingCallback = { context, iterator in
            while case let s = IOIteratorNext(iterator), s != 0 { IOObjectRelease(s) }
            if let context { Unmanaged<BoseUSBWatcher>.fromOpaque(context).takeUnretainedValue().changed() }
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            guard let match = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { continue }
            match["IOPropertyMatch"] = ["idVendor": 0x05a7]
            var it: io_iterator_t = 0
            if IOServiceAddMatchingNotification(port, type, match, callback, context, &it) == KERN_SUCCESS {
                while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }   // arm
                iterators.append(it)
            }
        }
    }

    deinit {
        iterators.forEach { IOObjectRelease($0) }
        if let port { IONotificationPortDestroy(port) }
    }
}

struct BoseError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

enum BoseUSB {
    static let helpersDir = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)

    @discardableResult
    static func run(_ name: String, _ args: [String], timeout: TimeInterval = 10) throws -> String {
        let url = helpersDir.appendingPathComponent(name)
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            throw BoseError("Helper \(name) is missing from the app bundle. Reinstall FlexSub.")
        }
        let p = Process(), pipe = Pipe(), done = DispatchSemaphore(value: 0)
        p.executableURL = url; p.arguments = args
        p.standardOutput = pipe; p.standardError = pipe
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { throw BoseError("Couldn't run \(name): \(error.localizedDescription)") }
        // Read while it runs so a full pipe can't stall the helper.
        var data = Data()
        let reader = DispatchQueue(label: "flexsub.helper-output")
        reader.async { data = pipe.fileHandleForReading.readDataToEndOfFile() }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate(); _ = done.wait(timeout: .now() + 1)
            log.error("\(name, privacy: .public) \(args.joined(separator: " "), privacy: .public) timed out")
            throw BoseError("The speaker didn't answer (\(name) timed out). Unplug it and plug it back in.")
        }
        reader.sync {}
        let text = String(data: data, encoding: .utf8) ?? ""
        let code = p.terminationStatus
        log.notice("\(name, privacy: .public) \(args.joined(separator: " "), privacy: .public) exited \(code)")
        guard code == 0 else {
            log.error("\(name, privacy: .public) output: \(summary(text), privacy: .public)")
            let hid = name != "native_usb"   // exit codes below are those of the HID helpers
            if hid && (code == 7 || (text.contains("Main ") && !text.contains("Main 1.0.20."))) {
                throw BoseError("Unsupported speaker firmware. Only SoundLink Flex (1st gen) firmware 1.0.20 is supported; nothing was changed.")
            }
            switch (hid, code) {
            case (_, 3): throw BoseError("The speaker's USB interface wasn't found. Unplug it and plug it back in.")
            case (_, 4): throw BoseError("More than one matching speaker was found. Connect only one speaker.")
            case (true, 5): throw BoseError("The speaker's control interface is busy. Quit other apps that talk to it and try again.")
            default: throw BoseError("Step \(name) \(args.first ?? "") failed (code \(code)). Unplug the speaker and plug it back in.")
            }
        }
        return text
    }

    /// Last meaningful output line for the log, without device responses (they can contain identifiers).
    private static func summary(_ text: String) -> String {
        let lines = text.split(separator: "\n").map(String.init).filter { !$0.contains("\"response\"") }
        return String((lines.last ?? "").prefix(200))
    }

    private static func wait<T>(_ seconds: TimeInterval, _ body: () -> T?) -> T? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let v = body() { return v }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < end
        return nil
    }

    /// Normal mode -> USB audio mode with the USB input selected. Blocking; call off the main thread.
    static func activate(progress: (String) -> Void) throws {
        let devices = BoseInventory.devices()
        guard devices.count == 1 else { throw BoseError("Connect only one speaker.") }
        var switched = false
        do {
            if devices[0].productID == 0x40fe {
                progress("Switching to USB audio…")
                try run("bose_mode", ["audio"]); switched = true
            }
            guard wait(12, { BoseInventory.devices().first { $0.productID == 0x40fa } }) != nil else {
                throw BoseError("The speaker didn't come back in USB audio mode. Unplug it and plug it back in.")
            }
            if CA.boseUSB() == nil { try run("native_usb", ["configure"]) }
            guard wait(8, { CA.boseUSB() }) != nil else { throw BoseError("macOS didn't create the speaker's audio device.") }
            progress("Selecting the speaker's USB input…")
            try run("bose_source", ["usb"]); switched = true
        } catch {
            // Return only a device we verified in this operation.
            if switched, BoseInventory.devices().first?.productID == 0x40fa { _ = try? run("bose_mode", ["normal"]) }
            throw error
        }
    }

    /// USB audio mode -> normal mode. Blocking; call off the main thread.
    static func returnToNormal() throws {
        guard BoseInventory.devices().first?.productID == 0x40fa else { return }
        do { try run("bose_mode", ["normal"]) }
        catch {
            // Standard configuration can recover an unpublished HID interface.
            try run("native_usb", ["configure"])
            try run("bose_mode", ["normal"])
        }
        guard wait(8, { BoseInventory.devices().first { $0.productID == 0x40fe } }) != nil else {
            throw BoseError("Couldn't confirm the speaker is back in normal mode.")
        }
    }
}
