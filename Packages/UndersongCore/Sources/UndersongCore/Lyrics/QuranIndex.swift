import Foundation

/// Finds which surah and ayah is being recited from the words heard, so a recitation
/// playing in any app can be followed ayah by ayah with its translation.
///
/// The Quran is about 78,000 words: lining the heard words up against all of it at once
/// would be slow, so rarer words first vote for the surahs they appear in, and the few
/// leading surahs are then lined up word by word (see `LyricAligner`).
public struct QuranIndex: Sendable {
    public struct Ayah: Sendable, Hashable {
        public let surah: Int
        public let ayah: Int
        public let text: String
        public init(surah: Int, ayah: Int, text: String) {
            self.surah = surah
            self.ayah = ayah
            self.text = text
        }
    }

    public struct Match: Sendable, Equatable {
        public let surah: Int
        /// The ayah the last heard word belongs to (1-based, as numbered in the mushaf).
        public let ayah: Int
        public let confidence: Double
        public let matchedWords: Int
        /// The ayah the words heard start in, when they span more than one.
        public let firstAyah: Int
        /// The last heard word's place in its ayah (0-based).
        public var word: Int = 0
    }

    /// Ayahs of each surah, in order (index 0 is ayah 1).
    public let surahs: [Int: [Ayah]]
    /// Surahs each normalised word appears in, and how many surahs that is (for weighting).
    private let wordSurahs: [String: Set<Int>]

    public init(ayahs: [Ayah]) {
        var bySurah: [Int: [Ayah]] = [:]
        var words: [String: Set<Int>] = [:]
        for a in ayahs {
            bySurah[a.surah, default: []].append(a)
            for w in TextNormalizer.tokens(a.text) where w.count >= 2 { words[w, default: []].insert(a.surah) }
        }
        for k in bySurah.keys { bySurah[k]?.sort { $0.ayah < $1.ayah } }
        surahs = bySurah
        wordSurahs = words
    }

    /// One surah as lyrics: one line per ayah, untimed (recitations vary in pace, so the
    /// heard words place each ayah).
    public func lyrics(surah: Int) -> Lyrics? {
        guard let ayahs = surahs[surah] else { return nil }
        let lines = ayahs.enumerated().map { LyricLine(id: $0.offset, start: nil, text: $0.element.text, source: .user) }
        return Lyrics(lines: lines, language: .arabic, source: .user)
    }

    /// The surahs the heard words most likely come from: each word votes for the surahs it
    /// appears in, a word found in few surahs counting more than one found everywhere.
    public func candidateSurahs(for heard: [HeardWord], top: Int = 3) -> [Int] {
        var votes: [Int: Double] = [:]
        let total = Double(max(surahs.count, 1))
        for word in Set(heard.flatMap { TextNormalizer.tokens($0.text) }) where word.count >= 2 {
            guard let found = wordSurahs[word], found.count < surahs.count else { continue }
            let weight = log(total / Double(found.count))
            for s in found { votes[s, default: 0] += weight }
        }
        return votes.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(top).map(\.key)
    }

    /// What reciters say before a surah, which isn't part of it: the ta'awwudh and the
    /// basmala (Al-Fatiha's first ayah, and in An-Naml 30). Left out when finding the surah,
    /// so a recitation's opening words don't pull every surah toward Al-Fatiha.
    static let openings: [[String]] = ["أعوذ بالله من الشيطان الرجيم", "بسم الله الرحمن الرحيم"].map(TextNormalizer.tokens)

    /// The heard words without the ta'awwudh and basmala (one word in them may be misheard).
    public static func withoutOpenings(_ heard: [HeardWord]) -> [HeardWord] {
        let keys = heard.map { TextNormalizer.tokens($0.text).joined(separator: " ") }
        var drop = Set<Int>()
        for pattern in openings where keys.count >= pattern.count {
            var i = 0
            while i + pattern.count <= keys.count {
                let same = pattern.indices.filter { keys[i + $0] == pattern[$0] }.count
                if keys[i] == pattern[0], same >= pattern.count - 1 {
                    drop.formUnion(i..<(i + pattern.count))
                    i += pattern.count
                } else {
                    i += 1
                }
            }
        }
        return drop.isEmpty ? heard : heard.indices.filter { !drop.contains($0) }.map { heard[$0] }
    }

    /// Where the heard words are being recited, or nil when they aren't (clearly) Quran.
    public func match(_ heard: [HeardWord], minimumWords: Int = 5, minimumConfidence: Double = 0.55) -> Match? {
        let heard = Self.withoutOpenings(heard)
        guard !heard.isEmpty else { return nil }
        var best: Match?
        for surah in candidateSurahs(for: heard) {
            guard let lyrics = lyrics(surah: surah),
                  let r = LyricAligner(lyrics: lyrics).align(heard), r.matchedWords >= minimumWords,
                  r.confidence >= minimumConfidence else { continue }
            let m = Match(surah: surah, ayah: r.lineIndex + 1, confidence: r.confidence, matchedWords: r.matchedWords,
                          firstAyah: (r.firstLineIndex ?? r.lineIndex) + 1, word: r.wordIndex)
            if best.map({ m.matchedWords > $0.matchedWords || (m.matchedWords == $0.matchedWords && m.confidence > $0.confidence) }) ?? true {
                best = m
            }
        }
        return best
    }
}
