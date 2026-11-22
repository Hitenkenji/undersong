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

        public init(lineIndex: Int, lineProgress: Double, wordIndex: Int) {
            self.lineIndex = lineIndex
            self.lineProgress = lineProgress
            self.wordIndex = wordIndex
        }
    }

    public private(set) var lyrics: Lyrics
    public private(set) var status: Status = .searching
    private let aligner: LyricAligner

    // Clock: lyricTime = anchorLyricTime + (clock - anchorClock) * rate
    private var anchorLyricTime: TimeInterval?
    private var anchorClock: TimeInterval = 0
    public private(set) var rate: Double = 1
    private var lastAlignment: AlignmentResult?
    private var lowConfidenceStreak = 0
    /// For unsynced lyrics we can only follow the line the aligner last heard.
    private var unsyncedLine = 0
    private var unsyncedWord = 0

    /// Fraction of matched words below which a window counts as "not matching".
    public var mismatchThreshold = 0.6
    /// Consecutive bad windows before giving up on the published lyrics.
    public var mismatchWindows = 3
    /// Drift larger than this is treated as a jump rather than smoothed.
    public var jumpThreshold: TimeInterval = 3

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
        }
    }

    /// Seeds the clock from an exact player position (Apple Music, or ShazamKit's
    /// predicted match offset). `clock` is the current playback-clock reading.
    public mutating func seed(songTime: TimeInterval, atClock clock: TimeInterval) {
        anchorLyricTime = songTime
        anchorClock = clock
        if status == .searching { status = .locked }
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
                rate = 1
            } else {
                // Gentle tempo estimate for sped-up / slowed versions.
                if let prev = lastAlignment, let prevTime = prev.lyricTime, result.heardAt - prev.heardAt > 4 {
                    let observed = (lyricTime - prevTime) / (result.heardAt - prev.heardAt)
                    if observed > 0.7 && observed < 1.4 { rate = rate * 0.6 + observed * 0.4 }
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
            guard lastAlignment != nil else { return nil }
            let words = max(1, lyrics.lines[unsyncedLine].words.count)
            return Position(lineIndex: unsyncedLine, lineProgress: Double(unsyncedWord + 1) / Double(words), wordIndex: unsyncedWord)
        }
        return Self.position(in: lyrics, at: t)
    }

    /// Line and word for a time in the original recording.
    public static func position(in lyrics: Lyrics, at t: TimeInterval) -> Position? {
        let lines = lyrics.lines
        guard let idx = lines.lastIndex(where: { ($0.start ?? .infinity) <= t }) else {
            return Position(lineIndex: 0, lineProgress: 0, wordIndex: -1)
        }
        let line = lines[idx]
        let start = line.start ?? t
        let end = lines[(idx + 1)...].lazy.compactMap(\.start).first ?? start + 5
        let span = max(0.1, min(end - start, 8))
        let progress = min(1, max(0, (t - start) / span))

        let wordIndex: Int
        if line.words.contains(where: { $0.start != nil }) {
            wordIndex = line.words.lastIndex(where: { ($0.start ?? .infinity) <= t }) ?? 0
        } else {
            wordIndex = min(line.words.count - 1, Int(progress * Double(line.words.count)))
        }
        return Position(lineIndex: idx, lineProgress: progress, wordIndex: wordIndex)
    }
}
