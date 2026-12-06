import Foundation

/// Follows mashups and medleys: several songs stitched together, sometimes returning to
/// an earlier one. Keeps a `LyricsTracker` per song heard in this session and, every
/// window, checks which song's lyrics the singing actually matches.
///
/// Song recognition (ShazamKit) adds songs as it identifies them, and is usually the first
/// to notice a switch. Alignment catches the switches recognition misses (remixed or
/// pitch-shifted segments) and flips back instantly when the mashup returns to a song it
/// already knows.
public struct MedleyTracker: Sendable {
    public enum Event: Equatable, Sendable {
        /// The active song is still the one being sung.
        case following(songKey: String)
        /// The active song jumped within its own timeline (a cut verse).
        case jumped(songKey: String, by: TimeInterval)
        /// The singing moved to another known song.
        case switched(from: String?, to: String)
        /// Not enough singing in this window to tell.
        case quiet
        /// None of the known songs match: translate what is heard instead.
        case unknownSegment
    }

    public struct Segment: Equatable, Sendable {
        public var songKey: String
        public var startedAt: TimeInterval
    }

    public private(set) var trackers: [String: LyricsTracker] = [:]
    public private(set) var activeKey: String?
    /// Order in which songs were played, including returns to earlier songs.
    public private(set) var segments: [Segment] = []
    private var missStreak = 0

    /// Minimum share of heard words that must match for a song to count.
    public var matchThreshold = 0.6
    /// How much better another song must match before we switch to it.
    public var switchMargin = 0.15
    /// Consecutive windows matching nothing before we call it an unknown segment.
    public var unknownWindows = 2

    public init() {}

    public var activeTracker: LyricsTracker? { activeKey.flatMap { trackers[$0] } }

    /// Extra lyrics offset found for a song timed for another cut (see `LyricsTracker`).
    public func versionOffset(songKey: String) -> TimeInterval { trackers[songKey]?.versionOffset ?? 0 }
    public var isMashup: Bool { Set(segments.map(\.songKey)).count > 1 }
    public var songKeys: [String] {
        var seen = Set<String>()
        return segments.map(\.songKey).filter { seen.insert($0).inserted }
    }

    /// Adds (or refreshes) a song and makes it active. `songTime` seeds the clock when
    /// recognition reported where in the song we are.
    public mutating func activate(songKey: String, lyrics: Lyrics, songTime: TimeInterval?, atClock clock: TimeInterval) {
        var tracker = trackers[songKey] ?? LyricsTracker(lyrics: lyrics)
        tracker.clearMismatch()
        if let songTime { tracker.seed(songTime: songTime, atClock: clock) }
        trackers[songKey] = tracker
        setActive(songKey, at: clock)
    }

    /// Adds a song without making it active, e.g. the other songs a mashup's title names.
    /// Alignment switches to it when its words are sung.
    public mutating func add(songKey: String, lyrics: Lyrics) {
        if trackers[songKey] == nil { trackers[songKey] = LyricsTracker(lyrics: lyrics) }
    }

    /// Re-seeds a known song from recognition without switching away from it.
    @discardableResult
    public mutating func seed(songKey: String, songTime: TimeInterval, atClock clock: TimeInterval,
                              source: SongClock.Source = .recognition) -> TimeInterval? {
        trackers[songKey]?.seed(songTime: songTime, atClock: clock, source: source)
    }

    /// Unsynced lyrics: the listener tapped the line being sung (see `LyricsTracker.placeUntimed`).
    public mutating func placeUntimed(songKey: String, line: Int, atClock clock: TimeInterval) {
        trackers[songKey]?.placeUntimed(line: line, atClock: clock)
    }

    /// Applies a lyrics offset remembered for this song's copy.
    public mutating func setBaseRate(_ rate: Double, songKey: String, atClock clock: TimeInterval) {
        trackers[songKey]?.setBaseRate(rate, atClock: clock)
    }

    public mutating func useVersionOffset(_ offset: TimeInterval, songKey: String) {
        trackers[songKey]?.useVersionOffset(offset)
    }

    /// Playback of the active song was paused for `seconds` (see `LyricsTracker.hold`).
    public mutating func hold(for seconds: TimeInterval) {
        guard let activeKey else { return }
        trackers[activeKey]?.hold(for: seconds)
    }

    public mutating func updateAnnotations(songKey: String, from lyrics: Lyrics) {
        trackers[songKey]?.updateAnnotations(from: lyrics)
    }

    /// Feeds ~10 s of heard words. Call every few seconds.
    public mutating func ingest(_ heard: [HeardWord], atClock clock: TimeInterval) -> Event {
        let wordCount = heard.reduce(0) { $0 + TextNormalizer.tokens($1.text).count }
        guard wordCount >= 3 else { return .quiet }

        // Score every known song on the same window.
        var scores: [String: Double] = [:]
        for (key, tracker) in trackers {
            scores[key] = tracker.score(heard)?.confidence ?? 0
        }
        let activeScore = activeKey.flatMap { scores[$0] } ?? 0
        let best = scores.max { $0.value < $1.value }

        if let best, best.key != activeKey, best.value >= matchThreshold, best.value >= activeScore + switchMargin {
            let from = activeKey
            trackers[best.key]?.clearMismatch()
            trackers[best.key]?.ingest(heard)
            setActive(best.key, at: clock)
            missStreak = 0
            return .switched(from: from, to: best.key)
        }

        guard let key = activeKey, var tracker = trackers[key] else {
            return noteMiss()
        }
        let status = tracker.ingest(heard)
        trackers[key] = tracker
        // The tracker keeps its last verdict on a weak window, so judge the miss by score.
        guard activeScore >= tracker.mismatchThreshold else { return noteMiss() }
        missStreak = 0
        if case .jumped(let by) = status { return .jumped(songKey: key, by: by) }
        return .following(songKey: key)
    }

    /// Lyrics position of the active song.
    public func position(atClock clock: TimeInterval) -> LyricsTracker.Position? {
        activeTracker?.position(atClock: clock)
    }

    private mutating func noteMiss() -> Event {
        missStreak += 1
        return missStreak >= unknownWindows ? .unknownSegment : .quiet
    }

    private mutating func setActive(_ key: String, at clock: TimeInterval) {
        if activeKey != key { segments.append(Segment(songKey: key, startedAt: clock)) }
        activeKey = key
    }
}
