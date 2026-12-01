import Foundation

/// Normalises lyric text and speech transcripts so they can be compared word by word,
/// whatever script they are in.
public enum TextNormalizer {
    /// Lowercases, strips punctuation and diacritics (including Arabic harakat and
    /// Devanagari nukta), and folds letter variants that recognisers and lyric sites
    /// spell differently (ي/ی, ك/ک, ة/ه, أ/إ/آ/ا).
    public static func normalize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars {
            switch scalar.value {
            // Arabic harakat, tanwin, shadda, sukun, superscript alef, tatweel
            case 0x064B...0x065F, 0x0670, 0x0640: continue
            // Quranic annotation marks (small high letters, pause and sajdah signs)
            case 0x0610...0x061A, 0x06D6...0x06ED: continue
            // Devanagari nukta and Gurmukhi nukta
            case 0x093C, 0x0A3C: continue
            case 0x064A, 0x06CC, 0x06D2, 0x0649: out.append(Unicode.Scalar(0x06CC)!)   // yeh variants → ی
            case 0x0643, 0x06A9: out.append(Unicode.Scalar(0x06A9)!)                   // kaf → ک
            case 0x0629, 0x06C1, 0x06BE, 0x06D5: out.append(Unicode.Scalar(0x0647)!)   // teh marbuta, heh variants → ه
            case 0x0623, 0x0625, 0x0622, 0x0671: out.append(Unicode.Scalar(0x0627)!)   // alef variants → ا
            default:
                if CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar) {
                    out.append(" ")
                } else {
                    out.append(scalar)
                }
            }
        }
        // Remove Latin diacritics (canción → cancion) without touching other scripts.
        let folded = String(out).applyingTransform(.stripCombiningMarks, reverse: false) ?? String(out)
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func tokens(_ text: String) -> [String] {
        normalize(text).split(separator: " ").flatMap { word -> [String] in
            // Chinese and Japanese don't put spaces between words: each character counts.
            guard word.unicodeScalars.contains(where: isCJK) else { return [String(word)] }
            var out: [String] = [], latin = ""
            for ch in word {
                if ch.unicodeScalars.contains(where: isCJK) {
                    if !latin.isEmpty { out.append(latin); latin = "" }
                    out.append(String(ch))
                } else {
                    latin.append(ch)
                }
            }
            if !latin.isEmpty { out.append(latin) }
            return out
        }
    }

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9D: true
        default: false
        }
    }

    /// 0…1 similarity based on Levenshtein distance over Unicode scalars.
    public static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }
}
