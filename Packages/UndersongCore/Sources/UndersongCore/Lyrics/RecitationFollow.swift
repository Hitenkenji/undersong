import Foundation

/// A recitation being followed: the surah, the ayah and word last heard, and the reciter's
/// pace, so the card can show where the reciter has got to by now rather than where they
/// were when the words were heard (the words reach the app several seconds late).
public struct RecitationFollow: Sendable, Equatable {
    public var surah: Int
    /// The ayah (1-based) and word in it (0-based) last heard, and when they were recited.
    public private(set) var ayah: Int
    public private(set) var word: Int
    public private(set) var heardAt: TimeInterval
    /// Words in each ayah of the text the heard words are matched against.
    public let wordCounts: [Int]
    /// Seconds per word, pauses between ayahs included: a guess on the slow side until it's
    /// learnt from one heard place to the next.
    public private(set) var secondsPerWord: Double = 1.4
    public private(set) var paceSamples = 0
    /// Something else is heard after each ayah (a translation read out, a talk on it): the
    /// card waits at the end of the ayah heard until the next one is, and the pace is learnt
    /// within ayahs only.
    public var waitsBetweenAyahs = false
    /// Where and when the recitation was first heard.
    public let startAyah: Int, startWord: Int, startedAt: TimeInterval

    public init(surah: Int, ayah: Int, word: Int, heardAt: TimeInterval, wordCounts: [Int]) {
        self.surah = surah
        self.ayah = ayah
        self.word = word
        self.heardAt = heardAt
        self.wordCounts = wordCounts.isEmpty ? [1] : wordCounts.map { max(1, $0) }
        startAyah = ayah
        startWord = word
        startedAt = heardAt
    }

    /// Seconds per word from where the recitation was first heard to the last place heard,
    /// pauses and all (a slow reciter's can be well over the per-word pace's cap), once it's
    /// a few words on.
    public var overallSecondsPerWord: Double? {
        let words = absolute(ayah: ayah, word: word) - absolute(ayah: startAyah, word: startWord)
        guard words >= 6, heardAt > startedAt else { return nil }
        return (heardAt - startedAt) / Double(words)
    }

    /// The word's place in the whole surah.
    public func absolute(ayah: Int, word: Int) -> Int {
        wordCounts.prefix(max(0, ayah - 1)).reduce(0, +) + word
    }

    /// Where the reciter has likely got to by `now`: from the last place heard, at the
    /// reciter's pace, up to 10 s on (6 s before the pace is known), and no further than the
    /// end of the next ayah (of this one, when something else comes between ayahs, or
    /// `holding`: something else has been heard since this ayah).
    public func predicted(at now: TimeInterval, holding: Bool = false) -> (ayah: Int, word: Int) {
        let lead = min(max(0, now - heardAt), paceSamples > 0 ? 10 : 6)
        let next = waitsBetweenAyahs || holding ? min(ayah, wordCounts.count) : min(ayah + 1, wordCounts.count)
        var target = min(absolute(ayah: ayah, word: word) + Int(lead / secondsPerWord),
                         absolute(ayah: next, word: wordCounts[next - 1] - 1))
        var a = 1
        while a < wordCounts.count, target >= wordCounts[a - 1] {
            target -= wordCounts[a - 1]
            a += 1
        }
        return (a, min(target, wordCounts[a - 1] - 1))
    }

    /// A newer heard place: the pace is learnt from how far it is from the last one.
    /// `elapsed`: the time between the two places to learn it from, when it isn't all of it
    /// (only the seconds the reciter's voice was heard, the pauses left out: the card is then
    /// moved on by those too, see `predicted`).
    public mutating func heard(ayah newAyah: Int, word newWord: Int, at time: TimeInterval, elapsed: TimeInterval? = nil) {
        let from = absolute(ayah: ayah, word: word), to = absolute(ayah: newAyah, word: newWord)
        if to > from, time - heardAt >= 2, !waitsBetweenAyahs || newAyah == ayah {
            let sample = min(2.5, max(0.35, (elapsed ?? (time - heardAt)) / Double(to - from)))
            secondsPerWord = paceSamples == 0 ? sample : secondsPerWord * 0.7 + sample * 0.3
            paceSamples += 1
        }
        ayah = newAyah
        word = newWord
        heardAt = time
    }
}
