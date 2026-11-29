import Foundation

/// Puts a line heard through the music (speech recognition's best guess) back onto the
/// real lyrics when it's one of them: a remix sings the original's lines over a new beat,
/// and a mashup's songs are known even when their order isn't. The lyric line is spelled
/// right and may already be translated; the heard one often has a word or two wrong.
public enum HeardLineMatcher {
    public struct Match: Equatable, Sendable {
        /// The lyric lines the heard words cover (one, or two when the clip spanned a line break).
        public var lines: [LyricLine]
        public var similarity: Double
    }

    /// The same words written by ear: spacing, doubled letters and long vowels differ
    /// between a recogniser and a lyrics site ("haare" / "hare", "dil-e" / "dile").
    static func soundKey(_ text: String, language: SongLanguage?) -> String {
        let roman = Transliterator.romanize(text, language: language, style: .casual).text
        let letters = TextNormalizer.normalize(roman).filter { $0.isLetter || $0.isNumber }
        var out = "", last: Character?
        for ch in letters {
            var c = ch
            if c == "w" { c = "v" }
            if c == "z" { c = "j" }
            if c == last { continue }
            out.append(c)
            last = c
        }
        return out
    }

    /// The lyric line (or pair of lines) that the heard text is, if it's close enough.
    public static func match(_ heard: String, in lyrics: [Lyrics], language: SongLanguage?, minimum: Double = 0.72) -> Match? {
        let key = soundKey(heard, language: language)
        guard key.count >= 10 else { return nil }
        var best: Match?
        for copy in lyrics {
            let lines = copy.lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            let keys = lines.map { soundKey($0.text, language: copy.language ?? language) }
            for i in lines.indices {
                var options: [([LyricLine], String)] = [([lines[i]], keys[i])]
                if i + 1 < lines.count { options.append(([lines[i], lines[i + 1]], keys[i] + keys[i + 1])) }
                for (covered, lineKey) in options where lineKey.count >= 6 {
                    // Lengths far apart can't be the same words.
                    let ratio = Double(min(key.count, lineKey.count)) / Double(max(key.count, lineKey.count))
                    guard ratio > 0.6 else { continue }
                    let score = TextNormalizer.similarity(key, lineKey)
                    if score >= minimum, score > (best?.similarity ?? 0) + 0.001 { best = Match(lines: covered, similarity: score) }
                }
            }
        }
        return best
    }
}
