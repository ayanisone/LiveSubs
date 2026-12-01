import Combine
import Foundation

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// App preferences, saved to UserDefaults as they change.
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    /// "sarvam" or "scribe"
    @Published var engine: String { didSet { d.set(engine, forKey: "engine") } }
    /// Sarvam output: "transcribe" (original, then translated) or "translate" (English straight from Sarvam)
    @Published var sarvamMode: String { didSet { d.set(sarvamMode, forKey: "sarvamMode") } }
    /// "auto" or an ISO-639-1 code
    @Published var language: String { didSet { d.set(language, forKey: "language") } }
    /// "" = system default output (follows changes); otherwise a Core Audio device UID
    @Published var deviceUID: String { didSet { d.set(deviceUID, forKey: "deviceUID") } }
    /// Capture what the Mac plays (the system tap).
    @Published var systemOn: Bool { didSet { d.set(systemOn, forKey: "systemOn") } }
    /// "off", "" = default input, or an input device UID
    @Published var micUID: String { didSet { d.set(micUID, forKey: "micUID") } }
    @Published var showOriginal: Bool { didSet { d.set(showOriginal, forKey: "showOriginal") } }
    @Published var showRoman: Bool { didSet { d.set(showRoman, forKey: "showRoman") } }
    @Published var showEnglish: Bool { didSet { d.set(showEnglish, forKey: "showEnglish") } }
    @Published var gateDB: Double { didSet { d.set(gateDB, forKey: "gateDB") } }
    @Published var fontSize: Double { didSet { d.set(fontSize, forKey: "fontSize") } }
    @Published var maxLines: Int { didSet { d.set(maxLines, forKey: "maxLines") } }
    @Published var clickThrough: Bool { didSet { d.set(clickThrough, forKey: "clickThrough") } }
    @Published var captionsVisible: Bool { didSet { d.set(captionsVisible, forKey: "captionsVisible") } }
    @Published var filterMusic: Bool { didSet { d.set(filterMusic, forKey: "filterMusic") } }
    /// Translate the line while it's still being spoken (English ~1 s behind speech).
    @Published var liveDrafts: Bool { didSet { d.set(liveDrafts, forKey: "liveDrafts") } }
    /// Swap in Sarvam's romanization on each finished line (the live line stays local and instant).
    @Published var sarvamRoman: Bool { didSet { d.set(sarvamRoman, forKey: "sarvamRoman") } }
    /// Caption strip background: "glass" (blur), "dark" (solid tint) or "clear" (text only).
    @Published var stripStyle: String { didSet { d.set(stripStyle, forKey: "stripStyle") } }
    /// Seconds of silence before old lines leave the caption strip (0 = keep them). The transcript keeps everything.
    @Published var clearAfter: Int { didSet { d.set(clearAfter, forKey: "clearAfter") } }
    @Published var anthropicModel: String { didSet { d.set(anthropicModel, forKey: "anthropicModel") } }

    private init() {
        d.register(defaults: [
            "engine": "sarvam",
            "sarvamMode": "transcribe",
            "language": "auto",
            "deviceUID": "",
            "systemOn": true,
            "micUID": "off",
            "showOriginal": true,
            "showRoman": true,
            "showEnglish": true,
            "gateDB": -50.0,
            "fontSize": 24.0,
            "maxLines": 2,
            "clickThrough": false,
            "captionsVisible": true,
            "filterMusic": true,
            "liveDrafts": true,
            "sarvamRoman": false,
            "stripStyle": "glass",
            "clearAfter": 6,
            "anthropicModel": "claude-haiku-5-5",
        ])
        engine = d.string(forKey: "engine") ?? "sarvam"
        sarvamMode = d.string(forKey: "sarvamMode") ?? "transcribe"
        language = d.string(forKey: "language") ?? "auto"
        deviceUID = d.string(forKey: "deviceUID") ?? ""
        systemOn = d.bool(forKey: "systemOn")
        micUID = d.string(forKey: "micUID") ?? "off"
        showOriginal = d.bool(forKey: "showOriginal")
        showRoman = d.bool(forKey: "showRoman")
        showEnglish = d.bool(forKey: "showEnglish")
        gateDB = d.double(forKey: "gateDB")
        fontSize = d.double(forKey: "fontSize")
        maxLines = d.integer(forKey: "maxLines")
        clickThrough = d.bool(forKey: "clickThrough")
        captionsVisible = d.bool(forKey: "captionsVisible")
        filterMusic = d.bool(forKey: "filterMusic")
        liveDrafts = d.bool(forKey: "liveDrafts")
        sarvamRoman = d.bool(forKey: "sarvamRoman")
        stripStyle = d.string(forKey: "stripStyle") ?? "glass"
        clearAfter = d.integer(forKey: "clearAfter")
        anthropicModel = d.string(forKey: "anthropicModel") ?? "claude-haiku-5-5"
    }
}

/// API keys, kept in ~/Library/Application Support/LiveSubs/keys.json with owner-only permissions.
/// (Not the Keychain: an unsigned rebuild would make macOS ask for Keychain access every time.)
final class KeyStore {
    static let shared = KeyStore()
    private var keys: [String: String] = [:]
    private let lock = NSLock()
    private let url: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveSubs", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base.appendingPathComponent("keys.json")
        if let data = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            keys = obj
        }
    }

    subscript(_ name: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return (keys[name] ?? "").trimmed
    }

    func set(_ name: String, _ value: String) {
        lock.lock()
        keys[name] = value.trimmed
        let snapshot = keys
        lock.unlock()
        guard let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

struct LangOption {
    let name: String
    let code: String   // "auto" or ISO-639-1
}

enum Languages {
    static let options: [LangOption] = [
        LangOption(name: "Auto-detect", code: "auto"),
        LangOption(name: "Hindi", code: "hi"),
        LangOption(name: "Bengali", code: "bn"),
        LangOption(name: "Tamil", code: "ta"),
        LangOption(name: "Telugu", code: "te"),
        LangOption(name: "Kannada", code: "kn"),
        LangOption(name: "Malayalam", code: "ml"),
        LangOption(name: "Marathi", code: "mr"),
        LangOption(name: "Gujarati", code: "gu"),
        LangOption(name: "Punjabi", code: "pa"),
        LangOption(name: "Odia", code: "or"),
        LangOption(name: "Assamese", code: "as"),
        LangOption(name: "Urdu", code: "ur"),
        LangOption(name: "English", code: "en"),
    ]

    /// Languages Sarvam translates (sarvam-translate:v1 covers all 22 scheduled languages).
    static let indic: Set<String> = [
        "hi", "bn", "ta", "te", "kn", "ml", "mr", "gu", "pa", "or", "as", "ur",
        "ne", "kok", "ks", "sd", "sa", "sat", "mni", "brx", "mai", "doi",
    ]

    private static let threeLetter: [String: String] = [
        "hin": "hi", "ben": "bn", "tam": "ta", "tel": "te", "kan": "kn", "mal": "ml",
        "mar": "mr", "guj": "gu", "pan": "pa", "ori": "or", "ory": "or", "asm": "as",
        "urd": "ur", "eng": "en", "nep": "ne", "san": "sa", "snd": "sd", "kas": "ks",
        "mai": "mai", "kok": "kok", "doi": "doi", "sat": "sat", "mni": "mni", "brx": "brx",
    ]

    /// "hi-IN", "hin", "HI" → "hi". Unknown 3-letter codes are kept as they are.
    static func normalize(_ code: String?) -> String? {
        guard var c = code?.trimmed.lowercased(), !c.isEmpty else { return nil }
        if let i = c.firstIndex(where: { $0 == "-" || $0 == "_" }) { c = String(c[..<i]) }
        if c == "od" { c = "or" }
        if c == "auto" || c == "unknown" { return nil }
        return threeLetter[c] ?? c
    }

    /// Languages Sarvam's transliterate API can romanize.
    static let sarvamRomanizable: Set<String> = ["hi", "bn", "gu", "kn", "ml", "mr", "or", "pa", "ta", "te"]

    /// Sarvam's language codes. Odia is "or-IN" for streaming STT but "od-IN" for text translation.
    static func sarvamCode(_ iso: String, forTranslate: Bool) -> String {
        if iso == "or" { return forTranslate ? "od-IN" : "or-IN" }
        return iso + "-IN"
    }
}
