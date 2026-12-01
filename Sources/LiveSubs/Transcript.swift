import Combine
import Foundation

struct CaptionLine: Identifiable, Equatable {
    let id: UUID
    var start: TimeInterval
    var end: TimeInterval
    var original: String
    var roman: String
    var english: String?
    var language: String?
    var isFinal: Bool
    var translating: Bool
}

/// Everything heard since the last Clear. Times are seconds since listening started.
final class TranscriptStore: ObservableObject {
    @Published private(set) var finals: [CaptionLine] = []
    @Published private(set) var partial: CaptionLine?

    var sessionStart = Date()
    /// When something last changed on screen (partial, final or translation).
    private(set) var lastActivity = Date()
    /// Finals before this index are kept in the transcript but no longer shown on the strip.
    @Published private(set) var displayFrom = 0
    private var partialStart: TimeInterval?
    private var now: TimeInterval { Date().timeIntervalSince(sessionStart) }

    func visible(maxLines: Int) -> [CaptionLine] {
        let limit = max(1, maxLines)
        let shown = displayFrom < finals.count ? Array(finals[displayFrom...]) : []
        var v = Array(shown.suffix(limit))
        if let p = partial { v.append(p) }
        if v.count > limit { v.removeFirst(v.count - limit) }
        return v
    }

    func setPartial(_ text: String, language: String?) {
        let t = text.trimmed
        guard !t.isEmpty else { partial = nil; return }
        lastActivity = Date()
        if partialStart == nil { partialStart = now }
        partial = CaptionLine(id: partial?.id ?? UUID(), start: partialStart ?? now, end: now,
                              original: t, roman: Romanizer.romanize(t), english: partial?.english,
                              language: language ?? partial?.language, isFinal: false, translating: false)
    }

    /// Adds a finished line and clears the partial. Returns the new line's id.
    @discardableResult
    func commit(original: String, english: String?, language: String?, translating: Bool) -> UUID? {
        let o = original.trimmed
        let e = english?.trimmed
        let startHint = partialStart
        let draft = partial?.english
        partial = nil
        partialStart = nil
        guard !o.isEmpty || !(e ?? "").isEmpty else { return nil }
        let end = now
        let words = max(1, o.split(separator: " ").count)
        let start = startHint ?? max(0, end - Double(words) * 0.4)
        let line = CaptionLine(id: UUID(), start: start, end: end, original: o.isEmpty ? (e ?? "") : o,
                               roman: Romanizer.romanize(o), english: e ?? (translating ? draft : nil), language: language,
                               isFinal: true, translating: translating)
        finals.append(line)
        lastActivity = Date()
        if finals.count > 5000 {
            let drop = finals.count - 5000
            finals.removeFirst(drop)
            displayFrom = max(0, displayFrom - drop)
        }
        return line.id
    }

    /// Final translation. If it failed (nil), the live draft stays.
    func setEnglish(_ id: UUID, _ text: String?) {
        guard let i = finals.lastIndex(where: { $0.id == id }) else { return }
        if let t = text?.trimmed, !t.isEmpty { finals[i].english = t; lastActivity = Date() }
        finals[i].translating = false
    }

    /// Sarvam's romanization of a finished line (replaces the local one).
    func setRoman(_ id: UUID, _ text: String?) {
        guard let t = text?.trimmed, !t.isEmpty, let i = finals.lastIndex(where: { $0.id == id }) else { return }
        finals[i].roman = t
    }

    /// Draft translation of the line still being spoken.
    func setPartialEnglish(_ id: UUID, _ text: String) {
        guard partial?.id == id else { return }
        partial?.english = text.trimmed
    }

    func markTranslating(_ id: UUID) {
        guard let i = finals.lastIndex(where: { $0.id == id }) else { return }
        finals[i].translating = true
    }

    func setLastLanguage(_ language: String) {
        guard let i = finals.indices.last, finals[i].language == nil else { return }
        finals[i].language = language
    }

    var hasVisibleFinals: Bool { displayFrom < finals.count }

    /// Empty the strip (subtitle-style) without touching the transcript.
    func clearDisplay() {
        displayFrom = finals.count
    }

    func clear() {
        displayFrom = 0
        finals.removeAll()
        partial = nil
        partialStart = nil
        sessionStart = Date()
    }

    // MARK: Export

    func srt() -> String {
        var out = ""
        var n = 1
        for l in finals {
            var body = [l.original.trimmed]
            if let e = l.english?.trimmed, !e.isEmpty, e.caseInsensitiveCompare(l.original.trimmed) != .orderedSame {
                body.append(e)
            }
            body = body.filter { !$0.isEmpty }
            guard !body.isEmpty else { continue }
            let end = max(l.end, l.start + 0.8)
            out += "\(n)\n\(stamp(l.start, ",")) --> \(stamp(end, ","))\n\(body.joined(separator: "\n"))\n\n"
            n += 1
        }
        return out
    }

    func plainText() -> String {
        finals.map { l -> String in
            var parts = ["[\(stamp(l.start, ".").dropFirst(3).prefix(5))] \(l.original)"]
            if l.roman != l.original && !l.roman.isEmpty { parts.append("        \(l.roman)") }
            if let e = l.english, !e.isEmpty, e != l.original { parts.append("        \(e)") }
            return parts.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private func stamp(_ t: TimeInterval, _ sep: String) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02ld:%02ld:%02ld%@%03ld", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, sep, ms % 1000)
    }
}
