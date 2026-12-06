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
        /// When the last matched word was heard.
        public var heardAt: TimeInterval?
        /// Where the matched words begin (the earliest one's ayah and word), and when it was
        /// heard: with the last, the reciter's pace.
        public var start: (ayah: Int, word: Int, heardAt: TimeInterval)?

        public init(surah: Int, ayah: Int, confidence: Double, matchedWords: Int, firstAyah: Int,
                    word: Int = 0, heardAt: TimeInterval? = nil, start: (ayah: Int, word: Int, heardAt: TimeInterval)? = nil) {
            self.surah = surah
            self.ayah = ayah
            self.confidence = confidence
            self.matchedWords = matchedWords
            self.firstAyah = firstAyah
            self.word = word
            self.heardAt = heardAt
            self.start = start
        }

        public static func == (a: Match, b: Match) -> Bool {
            a.surah == b.surah && a.ayah == b.ayah && a.confidence == b.confidence && a.matchedWords == b.matchedWords
                && a.firstAyah == b.firstAyah && a.word == b.word && a.heardAt == b.heardAt
                && a.start?.ayah == b.start?.ayah && a.start?.word == b.start?.word && a.start?.heardAt == b.start?.heardAt
        }
    }

    /// Where an alignment's matched words begin, with `first` the ayah of its line 0.
    static func start(of r: AlignmentResult, first: Int) -> (ayah: Int, word: Int, heardAt: TimeInterval)? {
        guard let line = r.firstMatchedLine, let word = r.firstMatchedWord, let at = r.firstHeardAt else { return nil }
        return (line + first, word, at)
    }

    /// Ayahs of each surah, in order (index 0 is ayah 1).
    public let surahs: [Int: [Ayah]]
    /// Surahs each normalised word appears in, and how many surahs that is (for weighting).
    private let wordSurahs: [String: Set<Int>]
    /// Each ayah's normalised words, by surah (index 0 is ayah 1).
    private let ayahWords: [Int: [Set<String>]]
    /// Words in each surah: a long one is lined up only around where the heard words are.
    private let surahLength: [Int: Int]
    /// Every two words that follow each other in the Quran, folded ("خلق فسوا"), and how
    /// often they do.
    private let pairs: [String: Int]
    /// The surahs two words follow each other in, for those found so in at most
    /// `rarePairSurahs` of them (see `candidateSurahs`).
    private let pairSurahs: [String: [Int]]
    static let rarePairSurahs = 3

    /// Lining heard words up word by word costs heard × surah words: past this many, only
    /// the stretch of the surah the heard words point to is lined up.
    static let longSurah = 600

    public init(ayahs: [Ayah]) {
        var bySurah: [Int: [Ayah]] = [:]
        var words: [String: Set<Int>] = [:]
        for a in ayahs {
            bySurah[a.surah, default: []].append(a)
            for w in Self.foldedTokens(a.text) where w.count >= 2 { words[w, default: []].insert(a.surah) }
        }
        for k in bySurah.keys { bySurah[k]?.sort { $0.ayah < $1.ayah } }
        surahs = bySurah
        wordSurahs = words
        var perAyah: [Int: [Set<String>]] = [:]
        var lengths: [Int: Int] = [:]
        var pairs: [String: Int] = [:]
        var pairIn: [String: Set<Int>] = [:]
        for (surah, list) in bySurah {
            let tokens = list.map { Self.foldedTokens($0.text) }
            perAyah[surah] = tokens.map(Set.init)
            lengths[surah] = tokens.reduce(0) { $0 + $1.count }
            let all = tokens.flatMap { $0 }
            for (a, b) in zip(all, all.dropFirst()) {
                pairs[a + " " + b, default: 0] += 1
                pairIn[a + " " + b, default: []].insert(surah)
            }
        }
        ayahWords = perAyah
        surahLength = lengths
        self.pairs = pairs
        pairSurahs = pairIn.filter { $0.value.count <= Self.rarePairSurahs }.mapValues { $0.sorted() }
    }

    /// Speech recognition writes a Quranic word's ending as it sounds: "فسواه", "المرعاة",
    /// "تنسا" for فسوى, المرعى, تنسى, and often drops or adds the article ("رحمن" for
    /// الرحمن). Both the text and the heard words are folded alike (a final ى or ي read as
    /// ا, a final اه or اة as ا, a leading ال left off) before they're compared, on top of
    /// `TextNormalizer`'s folding of letter shapes.
    public static func fold(_ text: String) -> String { foldedTokens(text).joined(separator: " ") }

    static func foldedTokens(_ text: String) -> [String] {
        TextNormalizer.tokens(withoutCutOffWords(text)).map { word in
            var w = word
            if w.count > 3, w.hasSuffix("اه") { w.removeLast() }
            if w.count > 2, w.hasSuffix("ی") { w.removeLast(); w.append("ا") }
            if w.count >= 6, w.hasPrefix("وال") || w.hasPrefix("فال") { w.removeFirst(3) }
            else if w.count >= 5, w.hasPrefix("ال") { w.removeFirst(2) }
            return w
        }
    }

    /// Without a word cut off where a clip ended, written ending in a tatweel ("بيـ...": Scribe's
    /// clip ended inside al-Mulk 1's "بيده"). No word ends in one; its letters lined up with
    /// nothing, counted against the match, and Husary's al-Mulk was found 2 s later.
    static func withoutCutOffWords(_ text: String) -> String {
        guard text.unicodeScalars.contains("\u{0640}") else { return text }
        return text.split(whereSeparator: \.isWhitespace).filter { token in
            let last = token.unicodeScalars.reversed().first { s in
                !(CharacterSet.punctuationCharacters.contains(s) || CharacterSet.symbols.contains(s)
                  || (0x064B...0x065F).contains(s.value) || s.value == 0x0670)
            }
            return last?.value != 0x0640
        }.joined(separator: " ")
    }

    /// A heard word cut off where its clip ended (see `withoutCutOffWords`): its letters, and
    /// when it was heard. Nil for any other word, or under two letters.
    static func cutOff(_ word: HeardWord?) -> (letters: String, time: TimeInterval)? {
        guard let word, word.text.split(whereSeparator: \.isWhitespace).count == 1, withoutCutOffWords(word.text).isEmpty else { return nil }
        let letters = TextNormalizer.normalize(word.text).filter { !$0.isWhitespace }
        return letters.count >= 2 ? (letters, word.time) : nil
    }

    /// A clip's last word as Scribe writes a word its clip ended inside, without a tatweel:
    /// two or three letters and a full stop or dash after them ("بي." for al-Mulk 1's "بيده").
    /// Its letters, and when it was heard. Nil for any other word (see `matchOpening`).
    static func endOfClipPart(_ word: HeardWord?) -> (letters: String, time: TimeInterval)? {
        guard let word, word.text.split(whereSeparator: \.isWhitespace).count == 1,
              let last = word.text.unicodeScalars.reversed().first(where: { !(0x064B...0x065F).contains($0.value) && $0.value != 0x0670 }),
              [".", "…", "-", "—", "\u{06D4}"].contains(Character(last)) else { return nil }
        let letters = TextNormalizer.normalize(word.text).filter { !$0.isWhitespace }
        return (2...3).contains(letters.count) ? (letters, word.time) : nil
    }

    /// The word of `lyrics` (folded) after the last one lined up in `r`: on in its line, or
    /// the next line's first.
    static func word(after r: AlignmentResult, in lyrics: Lyrics) -> (text: String, line: Int, word: Int)? {
        guard lyrics.lines.indices.contains(r.lineIndex) else { return nil }
        let here = lyrics.lines[r.lineIndex].text.split(separator: " ")
        if r.wordIndex + 1 < here.count { return (String(here[r.wordIndex + 1]), r.lineIndex, r.wordIndex + 1) }
        guard lyrics.lines.indices.contains(r.lineIndex + 1),
              let first = lyrics.lines[r.lineIndex + 1].text.split(separator: " ").first else { return nil }
        return (String(first), r.lineIndex + 1, 0)
    }

    /// Whether a word (folded) begins with a cut-off word's letters: as heard, or without
    /// the "ال" folding takes off.
    static func begins(_ word: String, with letters: String) -> Bool {
        var starts = [letters]
        for prefix in ["وال", "فال", "ال"] where letters.hasPrefix(prefix) { starts.append(String(letters.dropFirst(prefix.count))) }
        return starts.contains { $0.count >= 2 && word.hasPrefix($0) }
    }

    /// Clips' words, one clip after another, without the words a clip opens with that the
    /// clips before it already held (two words or more in a row): clips heard as Arabic
    /// overlap, a longer one taking in what a shorter one had. "لا إله إلا هو" heard twice put
    /// Ayat al-Kursi's first words at 58%, below the bar. `from`: the share of the clip's
    /// words left out, for placing the rest in its time.
    public static func withoutRepeatedWords(_ clips: [String]) -> [(text: String, from: Double)] {
        var kept: [String] = []
        return clips.map { clip in
            let parts = clip.split(whereSeparator: \.isWhitespace).map(String.init)
            let keys = parts.map { fold($0) }
            let tail = Array(kept.suffix(24))
            var drop = 0
            for k in stride(from: keys.count, through: 2, by: -1) {
                let run = Array(keys[0..<k])
                guard !run.contains(where: \.isEmpty), tail.count >= k else { continue }
                if (0...(tail.count - k)).contains(where: { Array(tail[$0..<($0 + k)]) == run }) { drop = k; break }
            }
            kept += keys.dropFirst(drop)
            return (parts.dropFirst(drop).joined(separator: " "), parts.isEmpty ? 0 : Double(drop) / Double(parts.count))
        }
    }

    /// Lines heard words up with folded ayahs. Folded words are short, so one letter
    /// misheard in a three-letter word ("شجو" for شجر) still counts as a near match.
    public static func aligner(_ lyrics: Lyrics) -> LyricAligner {
        var aligner = LyricAligner(lyrics: lyrics)
        aligner.fuzzyThreshold = 0.66
        return aligner
    }

    /// A pause this long between heard words (a reciter's breath between ayahs, a clip that
    /// heard nothing) lets the words after it match further on in the surah.
    public static let pause: TimeInterval = 2.5

    /// How many of a surah's first words may go unheard for what's heard after a basmala to
    /// be taken as its start (see `matchOpening`).
    static let openingWordsLost = 3

    /// Heard words folded the same way, for comparing with `matchLyrics`.
    /// The heard words folded (see `fold`), without any that come to nothing (a cut-off word).
    public static func folded(_ heard: [HeardWord]) -> [HeardWord] {
        heard.compactMap { word in
            let text = fold(word.text)
            return text.isEmpty ? nil : HeardWord(text: text, time: word.time)
        }
    }

    /// Some of a surah's ayahs, folded for comparing with heard words (see `fold`): line 0
    /// is the range's first ayah. Not for showing.
    public func matchLyrics(surah: Int, ayahs range: ClosedRange<Int>) -> Lyrics? {
        guard var lyrics = lyrics(surah: surah, ayahs: range) else { return nil }
        lyrics.lines = lyrics.lines.map { LyricLine(id: $0.id, start: nil, text: Self.fold($0.text), source: .user) }
        return lyrics
    }

    /// One surah as lyrics: one line per ayah, untimed (recitations vary in pace, so the
    /// heard words place each ayah).
    public func lyrics(surah: Int) -> Lyrics? {
        lyrics(surah: surah, ayahs: 1...Int.max)
    }

    /// Some of a surah's ayahs (1-based) as lyrics: line 0 is the range's first ayah.
    public func lyrics(surah: Int, ayahs range: ClosedRange<Int>) -> Lyrics? {
        guard let ayahs = surahs[surah], !ayahs.isEmpty else { return nil }
        let lo = max(1, range.lowerBound), hi = min(ayahs.count, range.upperBound)
        guard lo <= hi else { return nil }
        let lines = ayahs[(lo - 1)...(hi - 1)].enumerated().map { LyricLine(id: $0.offset, start: nil, text: $0.element.text, source: .user) }
        return Lyrics(lines: lines, language: .arabic, source: .user)
    }

    /// The ayahs of `surah` the heard words most likely come from: all of a short surah;
    /// of a long one, the stretch of `span` ayahs where the most (and rarest) of them are.
    public func region(of surah: Int, for heard: [HeardWord], span: Int = 14) -> ClosedRange<Int> {
        let ayahs = ayahWords[surah] ?? []
        guard !ayahs.isEmpty else { return 1...1 }
        guard (surahLength[surah] ?? 0) > Self.longSurah, ayahs.count > span else { return 1...ayahs.count }
        let total = Double(max(surahs.count, 1))
        let words = Set(heard.flatMap { Self.foldedTokens($0.text) }.filter { $0.count >= 2 })
        var weights: [String: Double] = [:]
        for w in words { if let found = wordSurahs[w] { weights[w] = log(total / Double(found.count)) + 0.05 } }
        let score: [Double] = ayahs.map { ayah in
            var sum = 0.0
            for (w, weight) in weights where ayah.contains(w) { sum += weight }
            return sum
        }
        var sum = score.prefix(span).reduce(0, +)
        var best = sum, bestStart = 0
        for start in 1...(score.count - span) {
            sum += score[start + span - 1] - score[start - 1]
            if sum > best { best = sum; bestStart = start }
        }
        return (bestStart + 1)...(bestStart + span)
    }

    /// How much of what was heard is words of the Quran (0…1): most of it for a
    /// recitation, much less for a talk in Urdu or English, even one on the deen.
    public func quranicShare(_ heard: [HeardWord]) -> Double {
        let words = heard.flatMap { Self.foldedTokens($0.text) }.filter { $0.count >= 2 }
        guard !words.isEmpty else { return 0 }
        return Double(words.filter { wordSurahs[$0] != nil }.count) / Double(words.count)
    }

    /// The words of one clip that are being recited: runs of the Quran's words in the
    /// Quran's own order. A talk's "نبی علیہ السلام" is three of the Quran's
    /// words, but not as the Quran puts them, so it's left out even when the rest of the
    /// clip is an ayah. When most of the clip is the Quran's words (a recitation, a word or
    /// two misheard), a run of two is enough; otherwise (an ayah heard in the same clip as
    /// a translation of it) a run of `run` or more, or two words rarely found together.
    /// `run: .max`: recited clips only.
    public func recitedWords(_ heard: [HeardWord], run: Int = 3) -> [HeardWord] {
        let words = heard.filter { Self.foldedTokens($0.text).contains { $0.count >= 2 } }
        let folded = words.map { Self.foldedTokens($0.text).filter { $0.count >= 2 } }
        // How long each word is as said, its article too (folded, "الملك" is "ملك").
        let said = words.map { TextNormalizer.tokens($0.text).joined().count }
        let quranic = folded.map { $0.allSatisfy { wordSurahs[$0] != nil } }
        let mostly = words.count >= 3 && Double(quranic.filter { $0 }.count) >= 0.65 * Double(words.count)
        let shortest = mostly ? 2 : run
        var out: [HeardWord] = []
        var start = 0
        // Words k and k + 1 follow each other as in the Quran (two short ones, "من رب", only
        // next to longer ones that do). Short as said, not as folded: Husary's "له الملك", a
        // clip of its own after "ك الذي به.", was left out as two short words ("له ملك").
        func follows(_ k: Int, short: Bool) -> Bool {
            let a = folded[k].joined(separator: " "), b = folded[k + 1].joined(separator: " ")
            return (short || said[k] + said[k + 1] >= 6) && pairs[a + " " + b] != nil
        }
        // Two words found together in only a few places ("ونیسرک لیسرا"): a short ayah, or
        // one half heard. "رسول الله", said in every talk, is in the Quran too often to tell.
        func rare(_ k: Int) -> Bool {
            let a = folded[k].joined(separator: " "), b = folded[k + 1].joined(separator: " ")
            return a.count + b.count >= 6 && (pairs[a + " " + b] ?? .max) <= 3
        }
        for i in 0...words.count where i == words.count || !quranic[i] {
            let linked = (start..<max(start, i - 1)).filter { follows($0, short: false) }
            if var first = linked.first, var last = linked.last.map({ $0 + 1 }) {
                while first > start, follows(first - 1, short: true) { first -= 1 }
                while last + 1 < i, follows(last, short: true) { last += 1 }
                let short = last == first + 1 && rare(first) && (run < .max || words.count == 2)
                if last + 1 - first >= shortest || short { out += words[first...last] }
            }
            start = i + 1
        }
        return out
    }

    /// Whether two of the heard words, one after the other, are found together in only a
    /// few places in the Quran ("قدر فهدا"): words that tell where they're from.
    public func hasRarePair(_ heard: [HeardWord], atMost: Int = 2) -> Bool {
        let words = Self.withoutOpenings(heard).flatMap { Self.foldedTokens($0.text) }.filter { $0.count >= 2 }
        return zip(words, words.dropFirst()).contains { a, b in
            a.count + b.count >= 6 && (pairs[a + " " + b] ?? .max) <= atMost
        }
    }

    /// The surahs the heard words most likely come from: each word votes for the surahs it
    /// appears in, a word found in few surahs counting more than one found everywhere.
    public func candidateSurahs(for heard: [HeardWord], top: Int = 3) -> [Int] {
        var votes: [Int: Double] = [:]
        let total = Double(max(surahs.count, 1))
        let words = heard.flatMap { Self.foldedTokens($0.text) }.filter { $0.count >= 2 }
        for word in Set(words) {
            guard let found = wordSurahs[word], found.count < surahs.count else { continue }
            let weight = log(total / Double(found.count))
            for s in found { votes[s, default: 0] += weight }
        }
        // Two words heard one after the other that follow each other in only a few surahs
        // ("تبارك الذي": Al-Furqan and al-Mulk) count for those too, and those surahs are
        // lined up as well, if not among the first. By words alone (a half-heard one, "بيـ-",
        // voting for others), al-Mulk was ninth, and Husary's was found at 19.8 s, not 12.8.
        var paired: [Int] = []
        for pair in Set(zip(words, words.dropFirst()).map { $0 + " " + $1 }) {
            guard let found = pairSurahs[pair] else { continue }
            let weight = log(total / Double(found.count))
            for s in found {
                votes[s, default: 0] += weight
                if !paired.contains(s) { paired.append(s) }
            }
        }
        let ranked = votes.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.map(\.key)
        return Array(ranked.prefix(top)) + ranked.dropFirst(top).filter { paired.contains($0) }.prefix(top)
    }

    /// The heard words as a surah's start (its first `ayahs`), after a basmala: the best of
    /// every surah's. Looked up across the Quran, Al-Ikhlas's "قل هو الله احد" (with the
    /// basmala's last word heard again before it) lined up as well in Al-Baqarah 222, 80%,
    /// and that's where the card went. The basmala's own words heard again in front are left out.
    /// `unique`: nil when another surah's start lines up just as well ("قل أعوذ برب": two).
    public func matchOpening(_ heard: [HeardWord], ayahs: Int = 3, minimumWords: Int = 3, minimumConfidence: Double = 0.75,
                             unique: Bool = false) -> Match? {
        let basmala = Set(["بسم", "الرحمن", "الرحيم", "رحمن", "رحيم", "الرحیم", "رحیم"].map { Self.fold($0) })
        let opened = Array(Self.withoutOpenings(heard).drop { basmala.contains(Self.fold($0.text)) })
        // Not a clip opening with the last letter of the word before it ("تبارك", then "ك الذي"):
        // the clips' overlap.
        let kept = opened.indices.filter { i in
            let letter = Self.fold(opened[i].text)
            return i == 0 || letter.count != 1 || !Self.fold(opened[i - 1].text).hasSuffix(letter)
        }.map { opened[$0] }
        let words = Self.folded(kept)
        guard !words.isEmpty else { return nil }
        let cut = Self.cutOff(kept.last)
        // Or written whole with a full stop ("تبارك الذي بي."): the start of the next word only
        // when it's shorter than that word, and lined up with nothing else.
        let part = cut == nil ? Self.endOfClipPart(kept.last) : nil
        var best: Match?
        var bestSpan = Int.max
        var tied = false
        for surah in surahs.keys.sorted() {
            guard let lyrics = matchLyrics(surah: surah, ayahs: 1...ayahs),
                  var r = Self.aligner(lyrics).align(words, skipAfterPause: Self.pause) else { continue }
            // The last word cut off where its clip ended, the start of the surah's next word:
            // one more word lined up. Al-Mulk's "تبارك الذي بيـ" isn't Al-Furqan's "تبارك الذي
            // نزل": without it, Husary's al-Mulk waited for the next clip, 2.4 s on.
            if let cut, cut.time >= r.heardAt, let next = Self.word(after: r, in: lyrics), Self.begins(next.text, with: cut.letters) {
                r.confidence = (r.confidence * Double(words.count) + 1) / Double(words.count + 1)
                r.matchedWords += 1
                r.lastLineWords = next.line == r.lineIndex ? r.lastLineWords + 1 : 1
                r.spannedWords = r.spannedWords.map { $0 + 1 }
                r.lineIndex = next.line
                r.wordIndex = next.word
                r.heardAt = cut.time
            } else if let part, part.time > r.heardAt, let next = Self.word(after: r, in: lyrics),
                      next.text.count > part.letters.count, Self.begins(next.text, with: part.letters) {
                // Counted among the words heard already: lined up now instead of not.
                let n = Double(max(1, words.count))
                r.confidence = min(1, (r.confidence * n + 1) / n)
                r.matchedWords += 1
                r.lastLineWords = next.line == r.lineIndex ? r.lastLineWords + 1 : 1
                r.spannedWords = r.spannedWords.map { $0 + 1 }
                r.lineIndex = next.line
                r.wordIndex = next.word
                r.heardAt = part.time
            }
            guard r.matchedWords >= minimumWords, r.confidence >= minimumConfidence else { continue }
            // From the surah's first words (Al-Fatiha's after the basmala, its first ayah), a
            // word or three lost at most: "له الملك وهو" lined up in the middle of At-Taghabun's
            // first ayah, and Husary's al-Mulk was shown as it for 49 s.
            guard r.firstMatchedLine == (surah == 1 ? 1 : 0), (r.firstMatchedWord ?? .max) <= Self.openingWordsLost else { continue }
            let m = Match(surah: surah, ayah: r.lineIndex + 1, confidence: r.confidence, matchedWords: r.matchedWords,
                          firstAyah: (r.firstLineIndex ?? r.lineIndex) + 1, word: r.wordIndex, heardAt: r.heardAt,
                          start: Self.start(of: r, first: 1))
            let span = r.spannedWords ?? .max
            if best.map({ Self.better(m, span: span, than: $0, span: bestSpan) }) ?? true {
                best = m
                bestSpan = span
                tied = false
            } else if let b = best, m.matchedWords == b.matchedWords, abs(m.confidence - b.confidence) < 0.001, span == bestSpan {
                tied = true
            }
        }
        return unique && tied ? nil : best
    }

    /// The heard words' place in one surah around `ayah` (one before, six after), counting
    /// only the words of the Quran among them: a recitation picked up again with other
    /// speech around it (a translation read after each ayah, a talk going through it).
    public func match(_ heard: [HeardWord], surah: Int, around ayah: Int,
                      minimumWords: Int = 3, minimumConfidence: Double = 0.6) -> Match? {
        let words = Self.folded(heard.filter { quranicShare([$0]) > 0 })
        let lo = max(1, ayah - 1)
        guard !words.isEmpty, let lyrics = matchLyrics(surah: surah, ayahs: lo...(ayah + 6)),
              let r = Self.aligner(lyrics).align(words, near: ayah - lo, skipAfterPause: Self.pause),
              r.matchedWords >= minimumWords, r.confidence >= minimumConfidence else { return nil }
        return Match(surah: surah, ayah: r.lineIndex + lo, confidence: r.confidence, matchedWords: r.matchedWords,
                     firstAyah: (r.firstLineIndex ?? r.lineIndex) + lo, word: r.wordIndex, heardAt: r.heardAt,
                     start: Self.start(of: r, first: lo))
    }

    /// The words of an ayah (0-based, counted as in its plain text of `words` words) after
    /// which the Uthmani text marks a place to pause: ۖ ۗ ۚ ۘ ۛ ۜ (not ۙ, "don't stop here"),
    /// and not its last word. Where the two texts split words differently ("يا أيها" against
    /// "يَٰٓأَيُّهَا"), placed by their share of the way through.
    public static func waqfStops(uthmani: String, words: Int) -> [Int] {
        let marks: Set<UInt32> = [0x06D6, 0x06D7, 0x06D8, 0x06DA, 0x06DB, 0x06DC]
        let tokens = uthmani.split(whereSeparator: \.isWhitespace).filter { token in
            token.unicodeScalars.contains { (0x0620...0x064A).contains($0.value) || (0x0671...0x06D3).contains($0.value) }
        }
        guard !tokens.isEmpty, words > 0 else { return [] }
        var stops: [Int] = []
        for (i, token) in tokens.enumerated().dropLast() where token.unicodeScalars.contains(where: { marks.contains($0.value) }) {
            let word = tokens.count == words ? i : min(words - 1, Int((Double(i) + 0.5) * Double(words) / Double(tokens.count)))
            if word < words - 1, stops.last != word { stops.append(word) }
        }
        return stops
    }

    /// When the basmala among the heard words ends: its last word ("الرحيم") with two or more
    /// of its other three just before it (the last such one), and a word's length after that.
    /// Nil when there's none (the ta'awwudh alone, whose last word only looks like it).
    public static func basmalaEnd(in heard: [HeardWord]) -> TimeInterval? {
        let basmala = foldedTokens("بسم الله الرحمن الرحيم")
        guard basmala.count == 4 else { return nil }
        let keys = heard.map { foldedTokens($0.text).joined(separator: " ") }
        guard let last = keys.indices.last(where: { i in
            keys[i] == basmala[3] && Set(keys[max(0, i - 3)..<i]).intersection(basmala[0...2]).count >= 2
        }) else { return nil }
        let step = heard.count > 1 ? (heard[heard.count - 1].time - heard[0].time) / Double(heard.count - 1) : 0.6
        return heard[last].time + min(1, max(0.3, step))
    }

    /// What reciters say before a surah, which isn't part of it: the ta'awwudh and the
    /// basmala (Al-Fatiha's first ayah, and in An-Naml 30). Left out when finding the surah,
    /// so a recitation's opening words don't pull every surah toward Al-Fatiha.
    static let openings: [[String]] = ["أعوذ بالله من الشيطان الرجيم", "بسم الله الرحمن الرحيم"].map(TextNormalizer.tokens)

    /// Blessings said after a name in every talk ("رضی اللہ عنہم", "سبحانہ و تعالیٰ"), and
    /// the words said after a recitation ("صدق الله العظيم", "الحمد لله رب العالمين"): their
    /// words are in the Quran, but said in a talk they aren't a recitation.
    static let honorifics: [[String]] = [
        "رضي الله عنه", "رضي الله عنهم", "رضي الله عنها", "رضي الله عنهما", "سبحانه وتعالى",
        "صلى الله عليه وسلم", "عليه السلام", "عليهم السلام", "جل جلاله", "صدق الله العظيم",
    ].map { foldedTokens($0) } + [praise]
    static let praise = foldedTokens("الحمد لله رب العالمين")
    /// Al-Fatiha's second ayah going on into its third: then it's the recitation.
    static let fatihaGoesOn = foldedTokens("الرحمن الرحيم")

    /// The heard words without the blessings said after names and the closing said after
    /// a recitation.
    /// `keepingPraiseWithin`: the words come just after a basmala, in a recitation being
    /// followed: "الحمد لله رب العالمين" starting among the first this many of them is
    /// Al-Fatiha's 2nd ayah, not a talk's opening (UnderSong turned to Alafasy's Al-Fatiha
    /// on it, then dropped it, and found the surah at 31.5 s, from its 5th ayah).
    public static func withoutHonorifics(_ heard: [HeardWord], keepingPraiseWithin leading: Int = 0) -> [HeardWord] {
        let keys = heard.map { foldedTokens($0.text).joined(separator: " ") }
        var drop = Set<Int>()
        for pattern in honorifics where !pattern.isEmpty && keys.count >= pattern.count {
            for i in 0...(keys.count - pattern.count) where pattern.indices.allSatisfy({ keys[i + $0] == pattern[$0] }) {
                let end = i + pattern.count
                if pattern == praise, end < keys.count, keys[end] == fatihaGoesOn.first { continue }
                if pattern == praise, i < leading { continue }
                drop.formUnion(i..<end)
            }
        }
        return heard.indices.filter { !drop.contains($0) }.map { heard[$0] }
    }

    /// Whether an ayah's words are said only there in its surah (not a refrain, like
    /// Ar-Rahman's "فبأي آلاء ربكما تكذبان").
    public func isUnique(surah: Int, ayah: Int) -> Bool {
        guard let list = surahs[surah], list.indices.contains(ayah - 1) else { return false }
        let key = Self.fold(list[ayah - 1].text)
        return list.filter { Self.fold($0.text) == key }.count == 1
    }

    /// The heard words without the ta'awwudh and basmala (one word in them may be misheard),
    /// and without three or more of their words in a row (a window of heard words that
    /// begins partway through one: "بالله من الشيطان الرجيم" isn't An-Nahl 98).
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
        for pattern in openings {
            for i in keys.indices where !drop.contains(i) {
                for p in pattern.indices where keys[i] == pattern[p] {
                    var run = 0
                    while i + run < keys.count, p + run < pattern.count, keys[i + run] == pattern[p + run] { run += 1 }
                    if run >= 3 { drop.formUnion(i..<(i + run)) }
                }
            }
        }
        return drop.isEmpty ? heard : heard.indices.filter { !drop.contains($0) }.map { heard[$0] }
    }

    /// Where the heard words are being recited, or nil when they aren't (clearly) Quran.
    public func match(_ heard: [HeardWord], minimumWords: Int = 5, minimumConfidence: Double = 0.55) -> Match? {
        match(heard, among: nil, minimumWords: minimumWords, minimumConfidence: minimumConfidence)
    }

    /// Where the heard words are in `surah` (one the video's title names), or nil when
    /// they aren't (clearly) in it.
    public func match(_ heard: [HeardWord], inSurah surah: Int, minimumWords: Int = 5, minimumConfidence: Double = 0.55) -> Match? {
        guard surahs[surah] != nil else { return nil }
        return match(heard, among: [surah], minimumWords: minimumWords, minimumConfidence: minimumConfidence)
    }

    /// `among`: the surahs to line the words up with; nil for the ones they point to most.
    private func match(_ heard: [HeardWord], among: [Int]?, minimumWords: Int, minimumConfidence: Double) -> Match? {
        // Folding twice isn't always the same as once (ئ comes out as ي, then ی): the
        // surahs are looked up from the words as heard, folded once like the index's.
        let raw = Self.withoutOpenings(heard)
        let heard = Self.folded(raw)
        guard !heard.isEmpty else { return nil }
        var best: Match?
        var bestSpan = Int.max
        for surah in among ?? candidateSurahs(for: raw) {
            let range = region(of: surah, for: raw)
            guard let lyrics = matchLyrics(surah: surah, ayahs: range),
                  let r = Self.aligner(lyrics).align(heard, skipAfterPause: Self.pause), r.matchedWords >= minimumWords,
                  r.confidence >= minimumConfidence else { continue }
            let first = range.lowerBound
            let m = Match(surah: surah, ayah: r.lineIndex + first, confidence: r.confidence, matchedWords: r.matchedWords,
                          firstAyah: (r.firstLineIndex ?? r.lineIndex) + first, word: r.wordIndex, heardAt: r.heardAt,
                          start: Self.start(of: r, first: first))
            let span = r.spannedWords ?? .max
            if best.map({ Self.better(m, span: span, than: $0, span: bestSpan) }) ?? true {
                best = m
                bestSpan = span
            }
        }
        return best
    }

    /// More words lined up, or as many as well, or as many as well and closer together: the
    /// words heard spread over fewer of the Quran's. After a pause the words between may go
    /// unheard, so "تبارك الذي ... على كل" lines up as fully across Al-Furqan's first two ayahs
    /// (twenty words apart) as in al-Mulk's first (seven), and Husary's al-Mulk was shown as
    /// Al-Furqan 2, the surah counted first.
    static func better(_ m: Match, span: Int, than b: Match, span bSpan: Int) -> Bool {
        if m.matchedWords != b.matchedWords { return m.matchedWords > b.matchedWords }
        if abs(m.confidence - b.confidence) >= 0.001 { return m.confidence > b.confidence }
        return span < bSpan
    }
}
