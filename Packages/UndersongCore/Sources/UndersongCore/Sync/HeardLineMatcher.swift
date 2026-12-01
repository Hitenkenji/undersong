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

    // MARK: Most of the line's words, in order

    /// Each word as it sounds, for comparing word by word.
    static func soundWords(_ text: String, language: SongLanguage?) -> [String] {
        TextNormalizer.tokens(Transliterator.romanize(text, language: language, style: .casual).text)
            .map { soundKey($0, language: nil) }.filter { $0.count >= 2 }
    }

    static func sameWord(_ a: String, _ b: String) -> Bool {
        a == b || (min(a.count, b.count) >= 4 && TextNormalizer.similarity(a, b) >= 0.75)
    }

    /// The words two lines share in the same order (longest common subsequence).
    static func sharedInOrder(_ a: [String], _ b: [String]) -> [String] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 1...a.count { for j in 1...b.count {
            table[i][j] = sameWord(a[i - 1], b[j - 1]) ? table[i - 1][j - 1] + 1 : max(table[i - 1][j], table[i][j - 1])
        } }
        var out: [String] = [], i = a.count, j = b.count
        while i > 0, j > 0 {
            if sameWord(a[i - 1], b[j - 1]) { out.append(a[i - 1]); i -= 1; j -= 1 }
            else if table[i - 1][j] >= table[i][j - 1] { i -= 1 } else { j -= 1 }
        }
        return out.reversed()
    }

    /// The lyric line the heard words mostly are, in order, with a few misheard or sung in
    /// another order ("hota hai ek baat phir na hoga" for "Ek baar hota hai, phir na hoga ye
    /// dobara"): too far apart letter by letter for `match`, but plainly the same line.
    public static func wordMatch(_ heard: String, in lyrics: [Lyrics], language: SongLanguage?) -> Match? {
        let words = soundWords(heard, language: language)
        guard words.count >= 4 else { return nil }
        var best: Match?
        for copy in lyrics {
            let lines = copy.lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            let lineWords = lines.map { soundWords($0.text, language: copy.language ?? language) }
            for i in lines.indices {
                var options: [([LyricLine], [String])] = [([lines[i]], lineWords[i])]
                if i + 1 < lines.count { options.append(([lines[i], lines[i + 1]], lineWords[i] + lineWords[i + 1])) }
                for (covered, theirs) in options where theirs.count >= 3 {
                    let shared = sharedInOrder(words, theirs)
                    guard shared.count >= 4, shared.filter({ $0.count >= 3 }).count >= 2,
                          Double(shared.count) >= 0.6 * Double(words.count),
                          Double(shared.count) >= 0.5 * Double(theirs.count) else { continue }
                    let score = Double(shared.count) / Double(max(words.count, theirs.count))
                    if score > (best?.similarity ?? 0) + 0.001 { best = Match(lines: covered, similarity: score) }
                }
            }
        }
        return best
    }

    // MARK: Clear enough to show

    /// Whether a line heard through the music is clear enough to show and translate.
    /// Over a heavy beat speech recognition returns scraps ("ول د"), one sound over and
    /// over, two scripts mixed ("…جات جا vidéo"), or made-up English in a Hindi song.
    public static func isClear(_ heard: String, language: SongLanguage?, minimumWords: Int = 3, allowEnglish: Bool = true,
                               speech: Bool = false) -> Bool {
        // Speech (captions) isn't sung over a beat: short words ("ke", "ki", "se") are most
        // of an Urdu sentence, and English words mix in. Only filler and repeats are out.
        if speech {
            let words = TextNormalizer.tokens(heard)
            return words.count >= 2 && Double(Set(words).count) / Double(words.count) >= 0.34
        }
        let letters = heard.filter(\.isLetter)
        let latin = letters.filter { $0.unicodeScalars.allSatisfy { $0.value < 0x0250 } }.count
        let other = letters.count - latin
        if latin >= 3, other >= 3 { return false }
        let words = TextNormalizer.tokens(Transliterator.romanize(heard, language: language, style: .casual).text)
        guard words.count >= minimumWords else { return false }
        if Double(words.filter { $0.count <= 2 }.count) / Double(words.count) >= 0.5 { return false }
        if Double(Set(words).count) / Double(words.count) < 0.5 { return false }
        // Told to hear Hindi, the recogniser writes it in Hindi or Urdu letters: English
        // letters with hardly a Hindi word among them are made up over the beat.
        if !allowEnglish, language?.isHindustani == true, other == 0 {
            let hindi = words.filter { ScreenTextInterpreter.romanisedWords.contains($0) }.count
            if ScreenTextInterpreter.looksEnglish(heard) || hindi < 2 { return false }
        }
        return true
    }
}
