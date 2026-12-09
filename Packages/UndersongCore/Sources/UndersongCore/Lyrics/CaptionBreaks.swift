import Foundation

/// Captions: where the words heard in one clip break into lines. Where the speech paused
/// (someone answering, a new thought) or a sentence ended, a new line starts, as long as
/// both sides have enough words to read (and translate) on their own, so a conversation
/// reads turn by turn instead of in clip-sized pieces.
public enum CaptionBreaks {
    /// From one word's start to the next's: a word itself lasts about half a second, so
    /// this is a pause of about a second or more.
    public static let pause: TimeInterval = 1.6

    public static func split(_ words: [HeardWord], pause: TimeInterval = pause, minimumWords: Int = 3) -> [[HeardWord]] {
        guard !words.isEmpty else { return [] }
        guard words.count >= minimumWords * 2 else { return [words] }
        var parts: [[HeardWord]] = []
        var current: [HeardWord] = []
        for (i, word) in words.enumerated() {
            if let previous = current.last, current.count >= minimumWords, words.count - i >= minimumWords,
               word.time - previous.time >= pause || endsSentence(previous.text) {
                parts.append(current)
                current = []
            }
            current.append(word)
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    /// A word that ends a sentence: ".", "?", "!", Urdu's "۔", Arabic's "؟", Hindi's "।",
    /// and Chinese and Japanese "。？！".
    public static func endsSentence(_ word: String) -> Bool {
        guard let last = word.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return ".?!۔؟।。？！".contains(last)
    }

    /// A caption joined onto the one before, without the words it starts with that the one
    /// before ended with: a word-by-word caption wrapping to a new line can show its last
    /// word again first ("…say next: \"Ulaika" | "Ulaika hadahumullah…" read "Ulaika Ulaika").
    /// Up to three words.
    public static func withoutRepeat(of before: String, in next: String) -> String {
        func key(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
        let had = before.split(whereSeparator: \.isWhitespace).map(key).filter { !$0.isEmpty }
        let words = next.split(whereSeparator: \.isWhitespace)
        let keys = words.map(key)
        for n in stride(from: min(3, had.count, words.count - 1), through: 1, by: -1)
            where Array(had.suffix(n)) == Array(keys.prefix(n)) && !keys.prefix(n).contains("") {
            return words.dropFirst(n).joined(separator: " ")
        }
        return next
    }
}
