import Foundation

/// Follows the song as it plays: keeps a clock that maps "now" to a position in the
/// lyrics, and corrects it whenever the aligner hears where the singer actually is.
///
/// This is the piece that handles the cases in the brief: shortened radio edits, sped-up
/// versions, cut verses and short clips. If the published lyrics keep failing to match,
/// it reports `.mismatch` so the app switches to transcribing the audio instead.
public struct LyricsTracker: Sendable {
    public enum Status: Equatable, Sendable {
        /// Waiting for the first confident alignment.
        case searching
        /// Lyrics are lined up with the audio.
        case locked
        /// Audio jumped relative to the published timing (cut, skip or repeat).
        case jumped(by: TimeInterval)
        /// Published lyrics don't match this version; fall back to live transcription.
        case mismatch
    }

    public struct Position: Equatable, Sendable {
        public var lineIndex: Int
        /// 0…1 progress through the current line, for karaoke highlighting.
        public var lineProgress: Double
        /// Index of the word being sung.
        public var wordIndex: Int
        /// Nobody is singing (intro, instrumental break, outro): show "♪" instead of a line.
        public var isBreak: Bool
        /// During a break, the line that comes next and how long until it starts.
        public var upcomingLineIndex: Int?
        public var upcomingIn: TimeInterval?

        public init(lineIndex: Int, lineProgress: Double, wordIndex: Int,
                    isBreak: Bool = false, upcomingLineIndex: Int? = nil, upcomingIn: TimeInterval? = nil) {
            self.lineIndex = lineIndex
            self.lineProgress = lineProgress
            self.wordIndex = wordIndex
            self.isBreak = isBreak
            self.upcomingLineIndex = upcomingLineIndex
            self.upcomingIn = upcomingIn
        }
    }

    public private(set) var lyrics: Lyrics
    public private(set) var status: Status = .searching
    private let aligner: LyricAligner

    // Clock: lyricTime = anchorLyricTime + (clock - anchorClock) * rate
    private var anchorLyricTime: TimeInterval?
    private var anchorClock: TimeInterval = 0
    public private(set) var rate: Double = 1
    /// The version's known speed against the lyrics' recording: a slowed upload plays the
    /// song at about 0.85×, so the lyrics move on that much slower (see `setBaseRate`).
    public private(set) var baseRate: Double = 1
    private var tempoSamples: [Double] = []
    private var lastAlignment: AlignmentResult?
    private var lowConfidenceStreak = 0
    /// For unsynced lyrics we can only follow the line the aligner last heard.
    private var unsyncedLine = 0
    private var unsyncedWord = 0
    /// Unsynced lyrics: the line the listener tapped as being sung, and when. Lines after it
    /// follow at about the time each takes to sing, until the sung words place them again.
    private var tappedLine: (line: Int, clock: TimeInterval)?

    /// Fraction of matched words below which a window counts as "not matching".
    public var mismatchThreshold = 0.6
    /// Consecutive bad windows before giving up on the published lyrics.
    public var mismatchWindows = 3
    /// Drift larger than this is treated as a jump rather than smoothed.
    public var jumpThreshold: TimeInterval = 3
    /// Song-recognition corrections smaller than this are eased in instead of snapped,
    /// so the highlight doesn't jitter on every re-match.
    public var snapThreshold: TimeInterval = 0.4
    /// For this long after an exact position (Shazam, Apple Music), small corrections from
    /// speech recognition are ignored: its word timings are much rougher.
    public var preciseHold: TimeInterval = 25

    /// When the published lyrics are timed for another cut of the song (film vs album),
    /// recognition positions and the lyrics' timings differ by a constant amount.
    public private(set) var versionOffset: TimeInterval = 0
    private var lastPreciseSeed: TimeInterval?
    private var offsetSamples: [TimeInterval] = []

    public init(lyrics: Lyrics) {
        self.lyrics = lyrics
        self.aligner = LyricAligner(lyrics: lyrics)
    }

    /// How well a window of heard words matches these lyrics, without changing state.
    /// Used by `MedleyTracker` to decide which song of a mashup is playing.
    public func score(_ heard: [HeardWord]) -> AlignmentResult? {
        aligner.align(heard, near: lastAlignment?.lineIndex)
    }

    /// Forget a mismatch verdict, e.g. when a mashup comes back to this song.
    public mutating func clearMismatch() {
        lowConfidenceStreak = 0
        if status == .mismatch { status = .searching }
    }

    /// Copies translations and transliterations into the tracked lyrics without
    /// disturbing sync. Line text must be unchanged.
    public mutating func updateAnnotations(from annotated: Lyrics) {
        guard annotated.lines.count == lyrics.lines.count else { return }
        for i in lyrics.lines.indices {
            lyrics.lines[i].translation = annotated.lines[i].translation
            lyrics.lines[i].transliteration = annotated.lines[i].transliteration
            lyrics.lines[i].note = annotated.lines[i].note
        }
    }

    /// Seeds the clock from an exact player position (Apple Music, or ShazamKit's
    /// predicted match offset). `clock` is the current playback-clock reading.
    /// Returns the correction applied (positive: the lyrics were behind).
    @discardableResult
    public mutating func seed(songTime: TimeInterval, atClock clock: TimeInterval) -> TimeInterval {
        let target = songTime + versionOffset
        var error: TimeInterval = 0
        if let predicted = lyricTime(atClock: clock) {
            error = target - predicted
            // Ease small corrections in; snap big ones (a seek, or the first lock).
            anchorLyricTime = abs(error) < snapThreshold ? predicted + error * 0.5 : target
        } else {
            anchorLyricTime = target
        }
        anchorClock = clock
        rate = baseRate
        lastPreciseSeed = clock
        if status == .searching || status == .mismatch { status = .locked }
        return error
    }

    /// The version plays the song at `rate` (slowed ≈ 0.85×, sped up ≈ 1.2×), known from
    /// its title and length. Keeps the current place.
    public mutating func setBaseRate(_ newRate: Double, atClock clock: TimeInterval) {
        guard abs(newRate - baseRate) > 0.001 else { return }
        if let t = lyricTime(atClock: clock) {
            anchorLyricTime = t
            anchorClock = clock
        }
        baseRate = newRate
        rate = newRate
        tempoSamples.removeAll()
    }

    /// Uses a lyrics offset learned earlier for this copy (see `versionOffset`).
    public mutating func useVersionOffset(_ offset: TimeInterval) {
        let delta = offset - versionOffset
        guard abs(delta) > 0.01 else { return }
        versionOffset = offset
        anchorLyricTime = anchorLyricTime.map { $0 + delta }
    }

    /// Playback was paused for `seconds`: the song didn't move on meanwhile, so it carries
    /// on from where it stopped.
    public mutating func hold(for seconds: TimeInterval) {
        if seconds > 0, let tapped = tappedLine { tappedLine = (line: tapped.line, clock: tapped.clock + seconds) }
        guard seconds > 0, anchorLyricTime != nil else { return }
        anchorClock += seconds
        lastPreciseSeed = lastPreciseSeed.map { $0 + seconds }
    }

    /// Feeds a recent window of recognised words. Call every few seconds.
    @discardableResult
    public mutating func ingest(_ heard: [HeardWord]) -> Status {
        let near = lastAlignment?.lineIndex
        guard let result = aligner.align(heard, near: near), result.confidence >= mismatchThreshold else {
            // Only count a window as a miss if there was a decent amount of speech in it.
            let wordCount = heard.reduce(0) { $0 + TextNormalizer.tokens($1.text).count }
            if wordCount >= 4 {
                lowConfidenceStreak += 1
                if lowConfidenceStreak >= mismatchWindows { status = .mismatch }
            }
            return status
        }
        lowConfidenceStreak = 0
        defer { lastAlignment = result }

        guard let lyricTime = result.lyricTime else {
            unsyncedLine = result.lineIndex
            unsyncedWord = result.wordIndex
            status = .locked
            return status
        }

        if let anchor = anchorLyricTime {
            let predicted = anchor + (result.heardAt - anchorClock) * rate
            let drift = lyricTime - predicted
            if abs(drift) > jumpThreshold {
                status = .jumped(by: drift)
                rate = baseRate
                offsetSamples.removeAll()
            } else if let seeded = lastPreciseSeed, result.heardAt - seeded < preciseHold {
                // Recognition gave an exact position recently. Trust it, but if the heard
                // words keep landing at the same distance from it, the lyrics are timed
                // for another version: shift them by that much.
                status = .locked
                offsetSamples.append(drift)
                if offsetSamples.count > 4 { offsetSamples.removeFirst() }
                if offsetSamples.count >= 3, let lo = offsetSamples.min(), let hi = offsetSamples.max(), hi - lo < 1.0 {
                    let mean = offsetSamples.reduce(0, +) / Double(offsetSamples.count)
                    if abs(mean) > 1.0 {
                        versionOffset += mean
                        anchorLyricTime = anchor + mean
                        offsetSamples.removeAll()
                    }
                }
                return status
            } else {
                // Tempo for sped-up / slowed versions. Heard word times are rough, so a
                // normal recording would drift if every estimate nudged the rate: only leave
                // 1× when the last three estimates all agree on a real change (over 6%).
                if let prev = lastAlignment, let prevTime = prev.lyricTime, result.heardAt - prev.heardAt > 4 {
                    let observed = (lyricTime - prevTime) / (result.heardAt - prev.heardAt)
                    if observed > 0.7 && observed < 1.4 {
                        tempoSamples.append(observed)
                        if tempoSamples.count > 3 { tempoSamples.removeFirst() }
                    }
                    let sorted = tempoSamples.sorted()
                    if sorted.count == 3, sorted.allSatisfy({ abs($0 - baseRate) > 0.06 }), (sorted[0] > baseRate) == (sorted[2] > baseRate) {
                        rate = sorted[1]
                    } else if sorted.count == 3 {
                        rate = baseRate
                    }
                }
                status = .locked
            }
        } else {
            status = .locked
        }
        anchorLyricTime = lyricTime
        anchorClock = result.heardAt
        return status
    }

    /// Estimated position in the original recording's timeline at `clock`.
    public func lyricTime(atClock clock: TimeInterval) -> TimeInterval? {
        anchorLyricTime.map { $0 + (clock - anchorClock) * rate }
    }

    /// Where the karaoke card should be at `clock`.
    public func position(atClock clock: TimeInterval) -> Position? {
        guard !lyrics.lines.isEmpty else { return nil }
        guard lyrics.isSynced, let t = lyricTime(atClock: clock) else {
            if !lyrics.isSynced, let tapped = tappedLine, (lastAlignment?.heardAt ?? -.infinity) < tapped.clock {
                return Self.estimatedPosition(in: lyrics, from: tapped.line, after: clock - tapped.clock)
            }
            guard lastAlignment != nil else { return nil }
            let words = max(1, lyrics.lines[unsyncedLine].words.count)
            return Position(lineIndex: unsyncedLine, lineProgress: Double(unsyncedWord + 1) / Double(words), wordIndex: unsyncedWord)
        }
        return Self.position(in: lyrics, at: t)
    }

    /// Unsynced lyrics: the listener says this line is being sung now.
    public mutating func placeUntimed(line: Int, atClock clock: TimeInterval) {
        guard !lyrics.isSynced, lyrics.lines.indices.contains(line) else { return }
        tappedLine = (line: line, clock: clock)
        unsyncedLine = line
        unsyncedWord = 0
        status = .locked
    }

    /// Where untimed lyrics have likely got to, `elapsed` seconds after `line` began: each
    /// line takes about as long as it does to sing, with a short breath between lines and a
    /// longer one at a verse break (a blank line).
    static func estimatedPosition(in lyrics: Lyrics, from line: Int, after elapsed: TimeInterval) -> Position? {
        var index = line, left = max(0, elapsed)
        while lyrics.lines.indices.contains(index) {
            let current = lyrics.lines[index]
            let isBlank = current.text.trimmingCharacters(in: .whitespaces).isEmpty
            let length = isBlank ? 3 : singingDuration(of: current) + 0.6
            if left < length {
                if isBlank {
                    return Position(lineIndex: index, lineProgress: 0, wordIndex: -1, isBreak: true,
                                    upcomingLineIndex: index + 1, upcomingIn: length - left)
                }
                let progress = min(1, left / max(0.1, length - 0.6))
                let words = max(1, current.words.count)
                return Position(lineIndex: index, lineProgress: progress, wordIndex: min(words - 1, Int(progress * Double(words))))
            }
            left -= length
            index += 1
        }
        // Past the last line: stay on it.
        guard let last = lyrics.lines.indices.last else { return nil }
        return Position(lineIndex: last, lineProgress: 1, wordIndex: max(0, lyrics.lines[last].words.count - 1))
    }

    /// Rough time it takes to sing a line, so we can tell when singing has stopped
    /// before the next timestamp (LRC files only time the start of each line).
    static func singingDuration(of line: LyricLine) -> TimeInterval {
        let syllables = line.words.reduce(0) { $0 + Self.weight(of: $1.text) }
        return max(2.5, min(9, Double(syllables) * 0.32 + 1.2))
    }

    /// Relative time a word takes to sing: roughly its syllables, at least 1.
    static func weight(of word: String) -> Int {
        if word.unicodeScalars.allSatisfy(\.isASCII) {
            var groups = 0
            var inVowel = false
            for ch in word.lowercased() {
                let vowel = "aeiouy".contains(ch)
                if vowel && !inVowel { groups += 1 }
                inVowel = vowel
            }
            return max(1, groups)
        }
        // Devanagari, Nastaliq, Gurmukhi…: about one syllable per two base letters.
        let letters = word.unicodeScalars.filter { $0.properties.generalCategory == .otherLetter || $0.properties.isAlphabetic && !$0.properties.isDiacritic && $0.properties.generalCategory != .nonspacingMark && $0.properties.generalCategory != .spacingMark }.count
        return max(1, (letters + 1) / 2)
    }

    /// Line and word for a time in the original recording.
    public static func position(in lyrics: Lyrics, at t: TimeInterval) -> Position? {
        let lines = lyrics.lines
        func upcoming(after t: TimeInterval) -> (Int, TimeInterval)? {
            guard let i = lines.firstIndex(where: { ($0.start ?? -.infinity) > t && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }),
                  let start = lines[i].start else { return nil }
            return (i, start - t)
        }
        guard let idx = lines.lastIndex(where: { ($0.start ?? .infinity) <= t }) else {
            // Before the first line: the intro.
            let next = upcoming(after: t)
            if let next, next.1 > 1 {
                return Position(lineIndex: 0, lineProgress: 0, wordIndex: -1, isBreak: true, upcomingLineIndex: next.0, upcomingIn: next.1)
            }
            return Position(lineIndex: 0, lineProgress: 0, wordIndex: -1)
        }
        let line = lines[idx]
        let start = line.start ?? t
        let nextStart = lines[(idx + 1)...].lazy.compactMap(\.start).first
        let sung = singingDuration(of: line)
        let next = upcoming(after: t)

        // An empty LRC line marks a break; so does a long gap after the line is sung. Singers
        // hold notes and lines run into each other far longer than the words take to say, so
        // only a clearly instrumental stretch counts: the line's slot is long, its words are
        // well past, and the next line is a while off. Otherwise the line stays up until the next.
        let isEmpty = line.text.trimmingCharacters(in: .whitespaces).isEmpty
        let slot = (nextStart ?? .infinity) - start
        let pastSinging = t > start + sung + 4
        let gapAhead = next.map { $0.1 } ?? .infinity
        if (isEmpty && gapAhead > 1) || (pastSinging && gapAhead > 4 && slot >= max(12, sung + 8)) {
            return Position(lineIndex: idx, lineProgress: 1, wordIndex: line.words.count,
                            isBreak: true, upcomingLineIndex: next?.0, upcomingIn: next?.1)
        }

        let span = max(0.5, min((nextStart ?? start + 5) - start, sung))
        let progress = min(1, max(0, (t - start) / span))

        let wordIndex: Int
        if line.words.contains(where: { $0.start != nil }) {
            wordIndex = line.words.lastIndex(where: { ($0.start ?? .infinity) <= t }) ?? 0
        } else if line.words.isEmpty {
            wordIndex = -1
        } else {
            // Spread the line's time over its words by how long each takes to sing.
            let weights = line.words.map { Double(weight(of: $0.text)) }
            let total = weights.reduce(0, +)
            var acc = 0.0
            var found = line.words.count - 1
            for (i, w) in weights.enumerated() {
                acc += w / total
                if progress < acc { found = i; break }
            }
            wordIndex = found
        }
        return Position(lineIndex: idx, lineProgress: progress, wordIndex: wordIndex)
    }
}
