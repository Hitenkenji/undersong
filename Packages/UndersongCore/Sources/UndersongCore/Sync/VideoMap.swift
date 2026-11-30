import Foundation

/// Where a particular video is in its song's lyrics, worked out once and kept for everyone:
/// a remix sings the original's lines in its own order, cuts some, repeats the hook and
/// plays its own beat between them. With the video's exact time (the app's own player),
/// the map places every line without hearing a word.
///
/// Each cue says "from this second of the video, the lyrics run from this point at `rate`"
/// (a line start in that LRCLIB copy), or "from here, nothing from the lyrics is sung"
/// (`lyricTime` < 0: the remix's own beat). Only times and the copy's id: never lyric text.
public struct VideoMap: Codable, Equatable, Sendable {
    public struct Cue: Codable, Equatable, Sendable {
        public var video: TimeInterval
        public var lyricTime: TimeInterval
        public init(video: TimeInterval, lyricTime: TimeInterval) {
            self.video = video
            self.lyricTime = lyricTime
        }
        public var isBeat: Bool { lyricTime < 0 }

        // Stored as a pair, [video, lyricTime], to keep maps small.
        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            video = try c.decode(Double.self)
            lyricTime = try c.decode(Double.self)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(video)
            try c.encode(lyricTime)
        }
    }

    /// The LRCLIB copy whose times the cues use.
    public var recordID: Int
    public var title: String
    public var artist: String
    /// The version's speed against that copy (0.85 for a slowed upload).
    public var rate: Double
    public var cues: [Cue]

    public init(recordID: Int, title: String, artist: String, rate: Double = 1, cues: [Cue]) {
        self.recordID = recordID
        self.title = title
        self.artist = artist
        self.rate = rate
        self.cues = cues.sorted { $0.video < $1.video }
    }

    /// The cue in force at `video` seconds, if the map starts by then.
    public func cue(atVideo video: TimeInterval) -> Cue? {
        cues.last { $0.video <= video }
    }

    /// Where the lyrics are at `video` seconds; nil before the first cue and during the
    /// remix's own beat.
    public func lyricTime(atVideo video: TimeInterval) -> TimeInterval? {
        guard let cue = cue(atVideo: video), !cue.isBeat else { return nil }
        return cue.lyricTime + (video - cue.video) * rate
    }

    /// Where the lyrics are at `video` seconds, as a line to show: the remix's own beat is
    /// a break with the line it goes back to next.
    public func position(in lyrics: Lyrics, atVideo video: TimeInterval) -> LyricsTracker.Position? {
        guard let cue = cue(atVideo: video) else {
            let next = cues.first { !$0.isBeat }
            return breakBefore(next, in: lyrics, at: video)
        }
        if cue.isBeat {
            let next = cues.first { $0.video > video && !$0.isBeat }
            return breakBefore(next, in: lyrics, at: video)
        }
        // A segment never runs past the next cue, so a cut part of the song never shows.
        return LyricsTracker.position(in: lyrics, at: cue.lyricTime + (video - cue.video) * rate)
    }

    private func breakBefore(_ next: Cue?, in lyrics: Lyrics, at video: TimeInterval) -> LyricsTracker.Position {
        let line = next.flatMap { n in lyrics.lines.lastIndex { ($0.start ?? .infinity) <= n.lyricTime + 0.01 } }
        return LyricsTracker.Position(lineIndex: max(0, (line ?? 0) - 1), lineProgress: 1, wordIndex: -1, isBreak: true,
                                      upcomingLineIndex: line, upcomingIn: next.map { $0.video - video })
    }
}
