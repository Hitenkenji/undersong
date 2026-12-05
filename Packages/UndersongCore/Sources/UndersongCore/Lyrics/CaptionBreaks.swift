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
}
