import Foundation

/// Speech recognisers often write Urdu, Arabic and Hindi with English punctuation ("کیا?",
/// "क्या."). A caption reads right with the script's own marks: ، ؛ ؟ in Arabic letters,
/// ۔ to end an Urdu sentence, । a Hindi one.
public enum CaptionPunctuation {
    /// `language`: the one spoken, when known (a short Urdu line can have no letter only
    /// Urdu uses).
    public static func native(_ text: String, language: SongLanguage? = nil) -> String {
        let script = Script.detect(in: text)
        let rightToLeft = script.isRightToLeft
        guard rightToLeft || script == .devanagari else { return text }
        // Urdu (and Punjabi in Shahmukhi) ends a sentence with ۔; Arabic and Farsi keep the dot.
        let urdu = script == .nastaliq || rightToLeft && (language == .urdu || language == .punjabi)
        let fullStop: Character? = urdu ? "۔" : script == .devanagari ? "।" : nil
        let chars = Array(text.replacingOccurrences(of: "...", with: "…"))
        let latin = { (c: Character?) in c.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false }
        var out = ""
        for (i, c) in chars.enumerated() {
            let before = i > 0 ? chars[i - 1] : nil, after = i + 1 < chars.count ? chars[i + 1] : nil
            // 3.5, 1,000 and youtube.com stay as they are.
            let inWord = latin(before) && latin(after) || (before?.isNumber ?? false) && (after?.isNumber ?? false)
            switch c {
            case "," where rightToLeft && !inWord: out.append("،")
            case ";" where rightToLeft: out.append("؛")
            case "?" where rightToLeft: out.append("؟")
            // "Dr." stays; "۲۰۲۰ میں." and "2020." end a sentence.
            case "." where !inWord && !(before.map({ $0.isASCII && $0.isLetter }) ?? false): out.append(fullStop ?? c)
            // No space before a mark: "بات ،" reads as a stray comma.
            case " " where after.map({ ",;?.!،؛؟۔।".contains($0) }) ?? false: continue
            default: out.append(c)
            }
        }
        return out
    }
}

/// Speech recognisers trained mostly on Arabic write Urdu and Farsi with Arabic's own
/// letter forms: ي and ك for the ی and ک every Urdu and Farsi reader expects, and Urdu's
/// ہ as Arabic ه. They look alike in some fonts but not in Nastaliq, and search and copy
/// treat them as different letters. Each is written as the language writes it.
public enum ScriptLetters {
    /// The language whose letters and marks a caption line takes. Until the spoken language
    /// has settled, the one set (Urdu) may not be the one heard: an Arabic podcast's first
    /// line came out in Urdu letters (ک ی ۔), a Farsi one's with ہ. Until then a line takes
    /// Urdu's forms only when it has a letter only Urdu uses; one in letters Urdu and Farsi
    /// share takes Farsi's (which leave ه as it is), and Arabic stays as it was written.
    public static func language(for text: String, said: SongLanguage?, settled: Bool) -> SongLanguage? {
        guard !settled, let said, said == .urdu || said == .punjabi || said == .persian else { return said }
        switch Script.detect(in: text) {
        case .nastaliq: return said == .persian ? .urdu : said
        case .persian: return .persian
        case .arabic: return nil
        default: return said
        }
    }

    public static func standard(_ text: String, for language: SongLanguage?) -> String {
        let urdu = language == .urdu || language == .punjabi
        guard urdu || language == .persian else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x064A, 0x0649: out.append("\u{06CC}")       // ي ى → ی
            case 0x0643: out.append("\u{06A9}")               // ك → ک
            case 0x0647 where urdu: out.append("\u{06C1}")    // ه → ہ (Farsi keeps ه)
            case 0x0640: continue                             // tatweel
            default: out.append(scalar)
            }
        }
        return String(out)
    }
}

/// Chinese and Japanese are written without spaces, but a recogniser can put one between
/// every character ("我 们 今 天"), and lines joined with a space get one too. Korean, which
/// spaces its words, is left alone, as are the spaces around a word in other letters.
public enum CJKSpacing {
    static func isCJK(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3000...0x30FF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v) || (0xFF00...0xFF65).contains(v)
    }

    /// The text without spaces between two Chinese or Japanese characters.
    public static func closed(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i].isWhitespace, let before = out.last, isCJK(before) {
                var j = i
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                if j < chars.count, isCJK(chars[j]) { i = j; continue }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    /// Two pieces of a line joined: with a space, unless both sides are Chinese or Japanese.
    public static func joined(_ a: String, _ b: String) -> String {
        guard let last = a.last, let first = b.first else { return a + b }
        return isCJK(last) && isCJK(first) ? a + b : a + " " + b
    }
}
