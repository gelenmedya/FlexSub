import Foundation

enum OutputMode: String, Codable, CaseIterable {
    case sub     // MacBook speakers + the Flex as a subwoofer
    case bose    // everything to the Flex
    case mac     // MacBook speakers only
}

struct Settings: Codable, Equatable {
    var mode: OutputMode = .sub
    var autoUSB = true          // switch Bose to USB audio mode when plugged in
    var enabled = true          // sub on/off inside sub mode
    var freq: Double = 120      // low-pass crossover for Bose (Hz)
    var gainDb: Double = 0      // sub level
    var invert = false          // polarity flip for the sub
    var hpf: Double = 35        // subsonic filter for the sub (Hz)
    var delayMs: Double = 0     // + delays the MacBook more, - delays the sub more
    var macGainDb: Double = 0   // MacBook speaker level
    var speakerGainDb: Double = -12 // speaker level in Speaker Only mode (the Mac volume applies on top)
    var followVolume = true     // the sub level follows the MacBook volume
    var refMac: Double?         // "normal" MacBook volume (scalar, for display)
    var refMacDb: Double?       // the same in dB; the sub level follows relative to this

    init() {}

    // Tolerant decoding: missing keys keep their defaults, so older files still load.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self), z = Settings()
        mode = try c.decodeIfPresent(OutputMode.self, forKey: .mode) ?? z.mode
        autoUSB = try c.decodeIfPresent(Bool.self, forKey: .autoUSB) ?? z.autoUSB
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? z.enabled
        freq = try c.decodeIfPresent(Double.self, forKey: .freq) ?? z.freq
        gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? z.gainDb
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? z.invert
        hpf = try c.decodeIfPresent(Double.self, forKey: .hpf) ?? z.hpf
        delayMs = try c.decodeIfPresent(Double.self, forKey: .delayMs) ?? z.delayMs
        macGainDb = try c.decodeIfPresent(Double.self, forKey: .macGainDb) ?? z.macGainDb
        speakerGainDb = try c.decodeIfPresent(Double.self, forKey: .speakerGainDb) ?? z.speakerGainDb
        followVolume = try c.decodeIfPresent(Bool.self, forKey: .followVolume) ?? z.followVolume
        refMac = try c.decodeIfPresent(Double.self, forKey: .refMac)
        refMacDb = try c.decodeIfPresent(Double.self, forKey: .refMacDb)
    }

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/FlexSub", isDirectory: true)
    static let url = directory.appendingPathComponent("config.json")
    /// Settings file of the pre-release name, read once if no current file exists.
    private static let legacyURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/BoseSub/config.json")

    static func load() -> Settings {
        for u in [url, legacyURL] {
            guard let data = try? Data(contentsOf: u) else { continue }
            do { return try JSONDecoder().decode(Settings.self, from: data) }
            catch { log.error("Settings file unreadable, using defaults: \(error.localizedDescription, privacy: .public)") }
        }
        return Settings()
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(self).write(to: Self.url, options: .atomic)
        } catch {
            log.error("Saving settings failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
