import CoreAudio
import Foundation

let systemObject = AudioObjectID(kAudioObjectSystemObject)

func addr(_ sel: AudioObjectPropertySelector,
          _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
          _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
}

enum CA {
    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel); var s: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &s) == noErr, let v = s else { return nil }
        return v.takeRetainedValue() as String
    }

    static func u32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = addr(sel, scope); var v: UInt32 = 0; var size = UInt32(4)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func ids(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = addr(sel, scope); var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / 4)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }

    static func devices() -> [AudioObjectID] { ids(systemObject, kAudioHardwarePropertyDevices) }

    static func outputChannels(_ dev: AudioObjectID) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput); var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16); defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Reported output latency in frames: device + safety offset + first stream.
    static func outputLatency(_ dev: AudioObjectID) -> Int {
        let out = kAudioObjectPropertyScopeOutput
        var total = Int(u32(dev, kAudioDevicePropertyLatency, out) ?? 0)
        total += Int(u32(dev, kAudioDevicePropertySafetyOffset, out) ?? 0)
        if let stream = ids(dev, kAudioDevicePropertyStreams, out).first {
            total += Int(u32(stream, kAudioStreamPropertyLatency) ?? 0)
        }
        return total
    }

    /// The SoundLink Flex in USB audio mode (same identity check as bose-usb-bridge).
    static func boseUSB() -> AudioObjectID? {
        devices().first { d in
            string(d, kAudioObjectPropertyName) == "Bose Flex SoundLink"
                && u32(d, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeUSB
                && outputChannels(d) == 2
        }
    }

    static func builtInSpeakers() -> AudioObjectID? {
        devices().first { d in
            outputChannels(d) > 0 && u32(d, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
        }
    }

    static func defaultOutput() -> AudioObjectID { u32(systemObject, kAudioHardwarePropertyDefaultOutputDevice) ?? 0 }

    static func setDefaultOutput(_ dev: AudioObjectID) {
        guard defaultOutput() != dev else { return }
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice); var v = dev
        AudioObjectSetPropertyData(systemObject, &a, 0, nil, 4, &v)
    }

    /// Output volume in dB, or nil when muted / unavailable.
    static func volumeDb(_ dev: AudioObjectID) -> Double? {
        for el in [kAudioObjectPropertyElementMain, 1] {
            var m = addr(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, el)
            var muted: UInt32 = 0; var msize = UInt32(4)
            if AudioObjectHasProperty(dev, &m), AudioObjectGetPropertyData(dev, &m, 0, nil, &msize, &muted) == noErr,
               muted != 0 { return nil }
            var a = addr(kAudioDevicePropertyVolumeDecibels, kAudioObjectPropertyScopeOutput, el)
            var db = Float32(0); var size = UInt32(4)
            if AudioObjectHasProperty(dev, &a), AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &db) == noErr {
                return Double(db)
            }
        }
        return nil
    }

    static func volumeScalar(_ dev: AudioObjectID) -> Float? {
        var a = addr(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput)
        var v = Float32(0); var size = UInt32(4)
        guard AudioObjectHasProperty(dev, &a), AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v
    }

    static func isAlive(_ dev: AudioObjectID) -> Bool { (u32(dev, kAudioDevicePropertyDeviceIsAlive) ?? 0) != 0 }

    static func ownProcessObject() -> AudioObjectID? {
        var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid(); var obj = AudioObjectID(0); var size = UInt32(4)
        let st = AudioObjectGetPropertyData(systemObject, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &obj)
        return st == noErr && obj != kAudioObjectUnknown ? obj : nil
    }
}

/// Keeps Core Audio property listeners alive and removes them on clear().
final class AudioListeners {
    private var entries: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    @discardableResult
    func add(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
             element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
             _ handler: @escaping () -> Void) -> Bool {
        var a = addr(sel, scope, element)
        guard AudioObjectHasProperty(obj, &a) else { return false }
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        guard AudioObjectAddPropertyListenerBlock(obj, &a, DispatchQueue.main, block) == noErr else { return false }
        entries.append((obj, a, block))
        return true
    }

    func clear() {
        for (obj, a, block) in entries {
            var a = a
            AudioObjectRemovePropertyListenerBlock(obj, &a, DispatchQueue.main, block)
        }
        entries.removeAll()
    }
}
