import Foundation

/// Devanagari (Hindi) → Latin, with Hindi schwa deletion so "मोहब्बत" reads "mohabbat",
/// not "mohabbata".
enum DevanagariRomanizer {
    private struct Pair { let casual: String; let scholarly: String
        init(_ c: String, _ s: String? = nil) { casual = c; scholarly = s ?? c }
        func get(_ style: RomanizationStyle) -> String { style == .casual ? casual : scholarly }
    }

    private static let consonants: [Unicode.Scalar: Pair] = [
        "क": Pair("k"), "ख": Pair("kh"), "ग": Pair("g"), "घ": Pair("gh"), "ङ": Pair("n", "ṅ"),
        "च": Pair("ch", "c"), "छ": Pair("chh", "ch"), "ज": Pair("j"), "झ": Pair("jh"), "ञ": Pair("n", "ñ"),
        "ट": Pair("t", "ṭ"), "ठ": Pair("th", "ṭh"), "ड": Pair("d", "ḍ"), "ढ": Pair("dh", "ḍh"), "ण": Pair("n", "ṇ"),
        "त": Pair("t"), "थ": Pair("th"), "द": Pair("d"), "ध": Pair("dh"), "न": Pair("n"),
        "प": Pair("p"), "फ": Pair("ph"), "ब": Pair("b"), "भ": Pair("bh"), "म": Pair("m"),
        "य": Pair("y"), "र": Pair("r"), "ल": Pair("l"), "व": Pair("v"),
        "श": Pair("sh", "ś"), "ष": Pair("sh", "ṣ"), "स": Pair("s"), "ह": Pair("h"),
        "ळ": Pair("l", "ḷ"),
        // Precomposed nukta letters
        "\u{0958}": Pair("q"), "\u{0959}": Pair("kh", "x"), "\u{095A}": Pair("gh", "ġ"), "\u{095B}": Pair("z"),
        "\u{095C}": Pair("d", "ṛ"), "\u{095D}": Pair("dh", "ṛh"), "\u{095E}": Pair("f"), "\u{095F}": Pair("y"),
    ]

    /// Consonant + nukta (U+093C) combinations.
    private static let nukta: [Unicode.Scalar: Unicode.Scalar] = [
        "क": "\u{0958}", "ख": "\u{0959}", "ग": "\u{095A}", "ज": "\u{095B}", "ड": "\u{095C}", "ढ": "\u{095D}", "फ": "\u{095E}", "य": "\u{095F}",
    ]

    private static let independentVowels: [Unicode.Scalar: Pair] = [
        "अ": Pair("a"), "आ": Pair("aa", "ā"), "इ": Pair("i"), "ई": Pair("ee", "ī"), "उ": Pair("u"),
        "ऊ": Pair("oo", "ū"), "ऋ": Pair("ri", "r̥"), "ए": Pair("e"), "ऐ": Pair("ai"), "ओ": Pair("o"),
        "औ": Pair("au"), "ऑ": Pair("o", "ô"),
    ]

    private static let matras: [Unicode.Scalar: Pair] = [
        "ा": Pair("a", "ā"), "ि": Pair("i"), "ी": Pair("i", "ī"), "ु": Pair("u"), "ू": Pair("u", "ū"),
        "ृ": Pair("ri", "r̥"), "े": Pair("e"), "ै": Pair("ai"), "ो": Pair("o"), "ौ": Pair("au"), "ॉ": Pair("o", "ô"),
    ]

    private static let virama: Unicode.Scalar = "्"
    private static let anusvara: Unicode.Scalar = "ं"
    private static let chandrabindu: Unicode.Scalar = "ँ"
    private static let visarga: Unicode.Scalar = "ः"

    /// One unit of a word: a consonant (with or without its inherent vowel) or a vowel.
    private enum Unit {
        case consonant(String, schwa: Bool)   // schwa = inherent "a" still present
        case vowel(String)
        case nasal(casual: String, scholarly: String)
        case other(String)

        var isVowelish: Bool {
            switch self {
            case .vowel: true
            case .consonant(_, let s): s
            default: false
            }
        }
        var isConsonant: Bool { if case .consonant = self { true } else { false } }
    }

    static func romanize(_ text: String, style: RomanizationStyle) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false)
            .map { romanizeWord(String($0), style: style) }
            .joined(separator: " ")
    }

    private static func romanizeWord(_ word: String, style: RomanizationStyle) -> String {
        let scalars = Array(word.unicodeScalars)
        var units: [Unit] = []
        var i = 0
        while i < scalars.count {
            var s = scalars[i]
            if i + 1 < scalars.count, scalars[i + 1] == "\u{093C}", let n = nukta[s] { s = n; i += 1 }

            if let c = consonants[s] {
                units.append(.consonant(c.get(style), schwa: true))
            } else if let m = matras[s], case .consonant(let c, _)? = units.last {
                units[units.count - 1] = .consonant(c, schwa: false)
                units.append(.vowel(m.get(style)))
            } else if s == virama, case .consonant(let c, _)? = units.last {
                units[units.count - 1] = .consonant(c, schwa: false)
            } else if let v = independentVowels[s] {
                units.append(.vowel(v.get(style)))
            } else if s == anusvara || s == chandrabindu {
                // A nasal after a bare consonant still carries that consonant's "a" (हंस = hans).
                units.append(.nasal(casual: "n", scholarly: s == anusvara ? "ṃ" : "̃"))
            } else if s == visarga {
                units.append(.other(style == .casual ? "h" : "ḥ"))
            } else if s == "\u{0964}" || s == "\u{0965}" {
                // । and ॥ end a sentence: a full stop in Latin letters.
                units.append(.other("."))
            } else if s == "\u{093C}" {
                // stray nukta
            } else {
                units.append(.other(String(s)))
            }
            i += 1
        }

        deleteSchwas(&units)

        var out = ""
        for u in units {
            switch u {
            case .consonant(let c, let schwa): out += c + (schwa ? "a" : "")
            case .vowel(let v): out += v
            case .nasal(let casual, let scholarly): out += style == .casual ? casual : scholarly
            case .other(let o): out += o
            }
        }
        if style == .casual { out = casualTidy(out) }
        return out
    }

    /// Hindi schwa deletion: drop the word-final inherent vowel, and a medial one in the
    /// context V C [a] C V (scanning right to left so deletions don't cascade).
    private static func deleteSchwas(_ units: inout [Unit]) {
        let letters = units.indices.filter { if case .other = units[$0] { false } else { true } }
        guard letters.count > 1 else { return }
        if let last = letters.last, case .consonant(let c, true) = units[last] {
            units[last] = .consonant(c, schwa: false)
        }
        var k = letters.count - 2
        while k >= 1 {
            let idx = letters[k]
            if case .consonant(let c, true) = units[idx] {
                let prevVowel = units[letters[k - 1]].isVowelish
                let nextIsCV: Bool = {
                    guard k + 1 < letters.count else { return false }
                    let n = units[letters[k + 1]]
                    guard case .consonant(_, let s) = n else { return false }
                    if s { return true }
                    if k + 2 < letters.count, case .vowel = units[letters[k + 2]] { return true }
                    return false
                }()
                if prevVowel && nextIsCV {
                    units[idx] = .consonant(c, schwa: false)
                    k -= 2 // the preceding syllable keeps its vowel
                    continue
                }
            }
            k -= 1
        }
    }

    /// Fan-style spellings: final "ee"/"oo" for long vowels read naturally only mid-word.
    private static func casualTidy(_ s: String) -> String {
        var out = s
        if out.hasSuffix("ee") && out.count > 3 { out = String(out.dropLast(2)) + "i" }
        return out
    }
}
