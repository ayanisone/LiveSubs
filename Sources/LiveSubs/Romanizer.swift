import Foundation

/// Offline romanization of Indian scripts into everyday "Hinglish"-style Latin text
/// (e.g. समझना → samajhna, भारत → bharat, ಕನ್ನಡ → kannada).
///
/// All nine Brahmic blocks share one layout (each is 0x80 wide with letters at the
/// same offsets), so one table covers Devanagari, Bengali/Assamese, Gurmukhi,
/// Gujarati, Odia, Tamil, Telugu, Kannada and Malayalam. Indo-Aryan scripts get
/// schwa deletion (final and medial, right to left); Dravidian scripts keep vowels.
/// Other non-Latin scripts (Urdu, Cyrillic…) fall back to ICU's Any-Latin.
enum Romanizer {
    private enum Family { case indoAryan, dravidian }

    private struct Script {
        let base: UInt32
        let family: Family
        let id: String
        let inherent: String
    }

    private static let scripts: [Script] = [
        Script(base: 0x0900, family: .indoAryan, id: "deva", inherent: "a"),
        Script(base: 0x0980, family: .indoAryan, id: "beng", inherent: "o"),
        Script(base: 0x0A00, family: .indoAryan, id: "guru", inherent: "a"),
        Script(base: 0x0A80, family: .indoAryan, id: "gujr", inherent: "a"),
        Script(base: 0x0B00, family: .indoAryan, id: "orya", inherent: "o"),
        Script(base: 0x0B80, family: .dravidian, id: "taml", inherent: "a"),
        Script(base: 0x0C00, family: .dravidian, id: "telu", inherent: "a"),
        Script(base: 0x0C80, family: .dravidian, id: "knda", inherent: "a"),
        Script(base: 0x0D00, family: .dravidian, id: "mlym", inherent: "a"),
    ]

    private static func script(for v: UInt32) -> Script? {
        guard v >= 0x0900 && v < 0x0D80 else { return nil }
        return scripts[Int((v - 0x0900) / 0x80)]
    }

    // Offsets within a block.
    private static let vowels: [UInt32: String] = [
        0x05: "a", 0x06: "aa", 0x07: "i", 0x08: "ee", 0x09: "u", 0x0A: "oo", 0x0B: "ri", 0x0C: "li",
        0x0D: "e", 0x0E: "e", 0x0F: "e", 0x10: "ai", 0x11: "o", 0x12: "o", 0x13: "o", 0x14: "au",
        0x60: "ri", 0x61: "li",
    ]
    private static let matras: [UInt32: String] = [
        0x3E: "a", 0x3F: "i", 0x40: "i", 0x41: "u", 0x42: "u", 0x43: "ri", 0x44: "ri",
        0x45: "e", 0x46: "e", 0x47: "e", 0x48: "ai", 0x49: "o", 0x4A: "o", 0x4B: "o", 0x4C: "au",
        0x62: "li", 0x63: "li",
    ]
    private static let consonants: [UInt32: String] = [
        0x15: "k", 0x16: "kh", 0x17: "g", 0x18: "gh", 0x19: "ng",
        0x1A: "ch", 0x1B: "chh", 0x1C: "j", 0x1D: "jh", 0x1E: "ny",
        0x1F: "t", 0x20: "th", 0x21: "d", 0x22: "dh", 0x23: "n",
        0x24: "t", 0x25: "th", 0x26: "d", 0x27: "dh", 0x28: "n", 0x29: "n",
        0x2A: "p", 0x2B: "ph", 0x2C: "b", 0x2D: "bh", 0x2E: "m",
        0x2F: "y", 0x30: "r", 0x31: "r", 0x32: "l", 0x33: "l", 0x34: "zh", 0x35: "v",
        0x36: "sh", 0x37: "sh", 0x38: "s", 0x39: "h",
        // precomposed nukta letters (Devanagari/Bengali/Gurmukhi/Odia share these slots)
        0x58: "q", 0x59: "kh", 0x5A: "gh", 0x5B: "z", 0x5C: "r", 0x5D: "rh", 0x5E: "f", 0x5F: "y",
        // Malayalam chillu letters (consonants with no vowel)
        0x7A: "n", 0x7B: "n", 0x7C: "r", 0x7D: "l", 0x7E: "l", 0x7F: "k",
    ]
    private static let consonantOverrides: [String: [UInt32: String]] = [
        "beng": [0x2F: "j", 0x70: "r", 0x71: "w"],   // য reads "j"; Assamese ৰ ৱ
        "taml": [0x24: "th"],
        "mlym": [0x24: "th"],
        "orya": [0x71: "w"],
        "telu": [0x58: "ts", 0x59: "dz", 0x5A: "r"],
        "knda": [0x5E: "zh"],
    ]
    private static let vowelOverrides: [String: [UInt32: String]] = [
        "beng": [0x05: "o"],
        "orya": [0x05: "o"],
    ]
    private static let nukta: [String: String] = [
        "k": "q", "kh": "kh", "g": "gh", "j": "z", "jh": "zh", "d": "r", "dh": "rh", "ph": "f", "y": "y",
    ]

    // MARK: - Public

    static func containsIndic(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.value >= 0x0900 && $0.value < 0x0D80 }
    }

    static func containsNonLatinLetters(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.value > 0x024F && CharacterSet.letters.contains($0) }
    }

    static func romanize(_ text: String) -> String {
        let s = text.precomposedStringWithCanonicalMapping
        guard containsNonLatinLetters(s) else { return text }

        var out = ""
        var word: [UInt32] = []
        var wordScript: Script?
        var other = ""

        func flushWord() {
            if let sc = wordScript, !word.isEmpty { out += romanizeWord(word, sc) }
            word.removeAll()
            wordScript = nil
        }
        func flushOther() {
            if !other.isEmpty { out += latinize(other) }
            other = ""
        }

        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v == 0x200C || v == 0x200D { continue }             // ZWNJ / ZWJ
            if v == 0x0964 || v == 0x0965 {                        // danda
                flushWord(); flushOther(); out += "."
                continue
            }
            if let sc = script(for: v) {
                flushOther()
                if let ws = wordScript, ws.base != sc.base { flushWord() }
                wordScript = sc
                word.append(v)
            } else {
                flushWord()
                other.unicodeScalars.append(scalar)
            }
        }
        flushWord()
        flushOther()
        return out
    }

    // MARK: - Brahmic words

    private enum VowelState {
        case inherent
        case explicit(String)
        case none
    }

    private enum Kind {
        case consonant(String)
        case vowel(String)
        case other(String)
    }

    private struct Unit {
        var kind: Kind
        var vowel: VowelState = .inherent
        var tail: [UInt32] = []   // 0x01 candrabindu, 0x02 anusvara, 0x03 visarga
    }

    private static func romanizeWord(_ scalars: [UInt32], _ script: Script) -> String {
        var units: [Unit] = []
        var geminateNext = false

        for v in scalars {
            let off = v - script.base
            if let c = consonantOverrides[script.id]?[off] ?? consonants[off] {
                var cc = c
                if geminateNext, let f = cc.first {
                    cc = String(f) + cc
                    geminateNext = false
                }
                // Bengali য after a half consonant is the y-phala (ব্যাংক → byank), not "j"
                if script.id == "beng" && off == 0x2F, let last = units.last, case .consonant = last.kind,
                   case .none = last.vowel {
                    cc = "y"
                }
                let chillu = script.id == "mlym" && off >= 0x7A && off <= 0x7F
                units.append(Unit(kind: .consonant(cc), vowel: chillu ? .none : .inherent))
            } else if off == 0x3C {
                // nukta modifies the consonant before it
                if let last = units.indices.last, case .consonant(let c) = units[last].kind {
                    units[last].kind = .consonant(nukta[c] ?? c)
                }
            } else if off == 0x4D {
                // virama: no vowel
                if let last = units.indices.last, case .consonant = units[last].kind {
                    units[last].vowel = .none
                }
            } else if let m = matras[off] {
                if let last = units.indices.last, case .consonant = units[last].kind, case .inherent = units[last].vowel {
                    units[last].vowel = .explicit(m)
                } else {
                    units.append(Unit(kind: .vowel(m)))
                }
            } else if let iv = vowelOverrides[script.id]?[off] ?? vowels[off] {
                units.append(Unit(kind: .vowel(iv)))
            } else if off == 0x01 || off == 0x02 || off == 0x03 || (script.id == "guru" && off == 0x70) {
                if units.isEmpty { units.append(Unit(kind: .other(""))) }
                units[units.count - 1].tail.append(off == 0x70 ? 0x02 : off)
            } else if script.id == "guru" && off == 0x71 {
                geminateNext = true   // addak doubles the next consonant
            } else if off >= 0x66 && off <= 0x6F {
                units.append(Unit(kind: .other(String(off - 0x66))))
            } else if script.id == "deva" && off == 0x50 {
                units.append(Unit(kind: .other("om")))
            }
            // anything else (length marks, avagraha, accents) is dropped
        }

        let n = units.count
        guard n > 0 else { return "" }

        // Tamil voices k/t/th/p between vowels and after a nasal (நாடு → nadu, அந்த → andha).
        if script.id == "taml" && n > 1 {
            let soft: [String: String] = ["k": "g", "t": "d", "th": "dh", "p": "b"]
            for i in 1..<n {
                guard case .consonant(let c) = units[i].kind, let voiced = soft[c] else { continue }
                if case .none = units[i].vowel { continue }   // first half of a double (க்க) stays hard
                var afterSound = false
                switch units[i - 1].kind {
                case .vowel:
                    afterSound = true
                case .consonant(let prev):
                    if case .none = units[i - 1].vowel {
                        afterSound = ["ng", "ny", "n", "m"].contains(prev)
                    } else {
                        afterSound = true
                    }
                case .other:
                    afterSound = false
                }
                if afterSound { units[i].kind = .consonant(voiced) }
            }
        }

        var deleted = [Bool](repeating: false, count: n)

        func isConsonant(_ i: Int) -> Bool {
            if case .consonant = units[i].kind { return true }
            return false
        }
        func hasInherent(_ i: Int) -> Bool {
            guard isConsonant(i) else { return false }
            if case .inherent = units[i].vowel { return true }
            return false
        }
        func isHalf(_ i: Int) -> Bool {
            guard isConsonant(i) else { return false }
            if case .none = units[i].vowel { return true }
            return false
        }
        func voiced(_ i: Int) -> Bool {
            switch units[i].kind {
            case .vowel: return true
            case .other: return false
            case .consonant:
                switch units[i].vowel {
                case .inherent: return !deleted[i]
                case .explicit: return true
                case .none: return false
                }
            }
        }

        if script.family == .indoAryan && n > 1 {
            // final schwa goes, unless the word ends in a conjunct (mitra, patra)
            let last = n - 1
            if hasInherent(last) && units[last].tail.isEmpty && !isHalf(last - 1) {
                deleted[last] = true
            }
            // medial schwa: V C a C V → V C C V, scanning right to left
            if n > 2 {
                for i in stride(from: n - 2, through: 1, by: -1) {
                    guard hasInherent(i), units[i].tail.isEmpty,
                          voiced(i - 1), isConsonant(i + 1), voiced(i + 1) else { continue }
                    deleted[i] = true
                }
            }
        }

        var out = ""
        for i in 0..<n {
            let u = units[i]
            switch u.kind {
            case .consonant(let c):
                // half ñ/ṅ before its own class is just "n": লঞ্চ → loncho, not lonycho
                var sound = c
                if (c == "ny" || c == "ng"), case .none = u.vowel, i + 1 < n,
                   case .consonant(let next) = units[i + 1].kind,
                   ["ch", "chh", "j", "jh", "k", "kh", "g", "gh"].contains(next) {
                    sound = "n"
                }
                out += sound
                switch u.vowel {
                case .inherent: if !deleted[i] { out += script.inherent }
                case .explicit(let m): out += m
                case .none: break
                }
            case .vowel(let v):
                out += v
            case .other(let s):
                out += s
            }
            for t in u.tail {
                var next: String?
                if i + 1 < n, case .consonant(let c) = units[i + 1].kind { next = c }
                out += tailSound(t, next: next, wordFinal: i == n - 1, script: script)
            }
        }
        return out
    }

    private static func tailSound(_ t: UInt32, next: String?, wordFinal: Bool, script: Script) -> String {
        switch t {
        case 0x03: return "h"
        case 0x01: return "n"
        default:
            if script.id == "beng" { return "ng" }
            if let f = next?.first, "pbm".contains(f) { return "m" }
            if wordFinal && script.family == .dravidian { return "m" }
            return "n"
        }
    }

    private static func latinize(_ s: String) -> String {
        guard containsNonLatinLetters(s) else { return s }
        let latin = s.applyingTransform(.toLatin, reverse: false) ?? s
        return latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
    }
}
