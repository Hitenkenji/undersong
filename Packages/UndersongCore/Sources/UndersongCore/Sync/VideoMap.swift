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

/// Tap-along timings are made by people, so slips happen (a double tap, a tap on the wrong
/// line) and so does junk (tapping at random to earn free songs). `clean` takes out the
/// slips; `plausibility` says how much of a timing follows the song's own pacing, so junk
/// never earns rewards or gets shared. Agreement between two listeners (on the server) is
/// still what makes a timing everyone's.
public enum TimingQuality {
    /// Taps closer than this to the one before are a double tap.
    public static let doubleTap: TimeInterval = 0.35

    /// Sorted by video time (taps at the same moment keep their order), without slips:
    /// of two taps closer than `doubleTap` the later one stays (a correction: "no singing"
    /// then the line, or a redo after going back); the same line tapped again within
    /// 1.5 s, or "no singing" twice in a row, keeps the first. A line sung twice in a row
    /// (a remix repeating its hook) stays twice.
    public static func clean(_ cues: [VideoMap.Cue]) -> [VideoMap.Cue] {
        let ordered = cues.enumerated().sorted { ($0.element.video, $0.offset) < ($1.element.video, $1.offset) }.map(\.element)
        var out: [VideoMap.Cue] = []
        for cue in ordered {
            if let last = out.last {
                if cue.isBeat && last.isBeat { continue }
                if cue.lyricTime == last.lyricTime, cue.video - last.video < 1.5 { continue }
                if cue.video - last.video < doubleTap { out[out.count - 1] = cue; continue }
            }
            out.append(cue)
        }
        // A pile-up of taps at one moment (a slip): only the last of them stays.
        return out
    }

    /// Of the neighbouring line taps that follow the song's order closely (the next line
    /// within 20 s of the song), the share spaced like the song: the video's gap, at
    /// `rate`, within 0.55–1.8× the song's gap. Nil when fewer than 4 such pairs (a remix
    /// that jumps around all the time): nothing to judge by.
    public static func plausibility(_ cues: [VideoMap.Cue], rate: Double) -> Double? {
        let lines = cues.filter { !$0.isBeat }.sorted { $0.video < $1.video }
        var judged = 0, fine = 0
        for (a, b) in zip(lines, lines.dropFirst()) {
            let song = b.lyricTime - a.lyricTime
            guard song > 0.3, song < 20 else { continue }
            judged += 1
            let ratio = (b.video - a.video) * rate / song
            if ratio >= 0.55, ratio <= 1.8 { fine += 1 }
        }
        return judged >= 4 ? Double(fine) / Double(judged) : nil
    }

    /// Good enough to earn rewards and be shared: mostly spaced like the song, or a remix
    /// too rearranged to judge (agreement decides then).
    public static func isPlausible(_ cues: [VideoMap.Cue], rate: Double) -> Bool {
        (plausibility(cues, rate: rate) ?? 1) >= 0.6
    }
}
