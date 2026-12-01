import Foundation

/// Finds where a mapped video is when the app can't see its player: listening to the
/// YouTube app (full screen or in its picture in picture), only song recognition and the
/// sung words say where the song is. A remix sings the song in its own order, so "the
/// song is at 1:05" alone fits several moments of the video (every time the hook comes
/// back). Each reading votes for all of them; the video's moment that keeps getting
/// votes as it plays on is where the video is. From then on the video's map (see
/// `VideoMap`) places every line, beats and jumps included, the same as in the app's
/// own player.
///
/// The video's time is kept as `clock + offset` (it plays at normal speed); a reading of
/// the player's own time, when the screen shows it, is exact and settles it at once.
public struct VideoMapAligner: Sendable {
    public let map: VideoMap
    /// Video time = clock + offset, once two readings agree.
    public private(set) var offset: TimeInterval?

    private struct Vote { var offset: TimeInterval; var weight: Double; var reading: Int; var at: TimeInterval }
    private var votes: [Vote] = []
    private var readings = 0
    /// The best-supported places after the last reading (offset, weight, readings), for logs.
    public private(set) var leaders: [(offset: TimeInterval, weight: Double, readings: Int)] = []

    /// Readings older than this no longer vote (the video may have been moved since).
    public var memory: TimeInterval = 90
    /// Votes this close together are for the same moment.
    public var tolerance: TimeInterval = 2.5

    public init(map: VideoMap) { self.map = map }

    /// Where the video is at `clock`, once found.
    public func videoTime(atClock clock: TimeInterval) -> TimeInterval? { offset.map { clock + $0 } }

    /// Every moment of the video where the song is at `lyricTime`.
    public func videoTimes(forLyric lyricTime: TimeInterval) -> [TimeInterval] {
        var out: [TimeInterval] = []
        for (i, cue) in map.cues.enumerated() where !cue.isBeat {
            let end = i + 1 < map.cues.count ? map.cues[i + 1].video : cue.video + 600
            let v = cue.video + (lyricTime - cue.lyricTime) / map.rate
            // A little before the cue counts too: a line heard a moment early.
            if v >= cue.video - 0.75, v < end + 0.25 { out.append(max(cue.video, v)) }
        }
        return out
    }

    /// Song recognition or the words heard the song at `lyricTime` at `clock`.
    public mutating func add(lyricTime: TimeInterval, atClock clock: TimeInterval, weight: Double = 1) {
        add(lyricTimes: [lyricTime], atClock: clock, weight: weight)
    }

    /// Words heard that fit several places in the lyrics (a hook the song sings three
    /// times): one reading, voting for every moment of the video at any of them. The
    /// video's own order picks the right one as readings add up.
    public mutating func add(lyricTimes: [TimeInterval], atClock clock: TimeInterval, weight: Double = 1) {
        var moments: [TimeInterval] = []
        for m in lyricTimes.flatMap(videoTimes(forLyric:)).sorted() where moments.last.map({ m - $0 > 0.5 }) ?? true { moments.append(m) }
        guard !moments.isEmpty else { return }
        readings += 1
        // A reading that fits several moments votes for each, more weakly.
        let share = weight / Double(moments.count)
        votes += moments.map { Vote(offset: $0 - clock, weight: share, reading: readings, at: clock) }
        settle(at: clock)
    }

    /// The player's own time was read off the screen: exact.
    public mutating func add(videoTime: TimeInterval, atClock clock: TimeInterval) {
        readings += 1
        votes.append(Vote(offset: videoTime - clock, weight: 3, reading: readings, at: clock))
        settle(at: clock)
        offset = videoTime - clock
    }

    /// Four readings over at least 8 s back `place`: a seek, not one chorus line heard
    /// a few times where a sparse map has it only once.
    private func movedEnough(to place: TimeInterval, since: TimeInterval) -> Bool {
        var times: [Int: TimeInterval] = [:]
        for v in votes where v.at >= since && abs(v.offset - place) <= tolerance { times[v.reading] = v.at }
        guard times.count >= 4, let first = times.values.min(), let last = times.values.max() else { return false }
        return last - first >= 8
    }

    private mutating func settle(at clock: TimeInterval) {
        votes.removeAll { clock - $0.at > memory }
        // Each candidate moment's support: the weight of the votes near it, one per reading.
        func support(_ o: TimeInterval, since: TimeInterval = -.infinity) -> (weight: Double, readings: Int, median: TimeInterval) {
            var best: [Int: Vote] = [:]
            for v in votes where v.at >= since && abs(v.offset - o) <= tolerance {
                if let b = best[v.reading], b.weight >= v.weight { continue }
                best[v.reading] = v
            }
            let offsets = best.values.map(\.offset).sorted()
            let median = offsets.isEmpty ? o : offsets[offsets.count / 2]
            return (best.values.reduce(0) { $0 + $1.weight }, best.count, median)
        }
        let ranked = votes.map { ($0.offset, support($0.offset)) }.sorted { $0.1.weight > $1.1.weight }
        guard let top = ranked.first else { return }
        leaders = []
        for r in ranked where !leaders.contains(where: { abs($0.offset - r.1.median) <= tolerance }) {
            leaders.append((r.1.median, r.1.weight, r.1.readings))
            if leaders.count == 3 { break }
        }
        if let current = offset {
            // Placed: small corrections only, from readings that agree, so one late or
            // early reading can't make the lines step back and forth.
            let recent = support(current, since: clock - 30)
            let rival = ranked.first { abs($0.1.median - current) > tolerance * 2 }
            // Moved (a skip, a seek): a new place needs four readings over 8 s or more in the last 45 s,
            // while the last two readings didn't back the current one. A repeated line
            // alone (it fits both places) never moves it.
            let lastTwo = Set(votes.map(\.reading)).sorted().suffix(2)
            let lastBacked = votes.contains { lastTwo.contains($0.reading) && abs($0.offset - current) <= tolerance }
            if let rival, !lastBacked, movedEnough(to: rival.1.median, since: clock - 45),
               rival.1.weight > recent.weight {
                offset = rival.1.median
                return
            }
            if recent.readings >= 2 { offset = current + (recent.median - current) * 0.3 }
            return
        }
        // A first place needs two readings worth more than one clear one (a reading that
        // fits several places counts in part: two half readings aren't enough), and clearly
        // more than any other place.
        guard top.1.readings >= 2, top.1.weight >= 1.2 else { return }
        let rival = ranked.first { abs($0.0 - top.0) > tolerance }?.1.weight ?? 0
        guard top.1.weight >= rival * 1.5 else { return }
        offset = top.1.median
    }
}
