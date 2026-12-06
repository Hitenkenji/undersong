import Foundation

/// Where in the song we are: one estimate built from every reading of the song's
/// position, each weighed by how precise its source is.
///
/// A reading says "at session clock `clock` the song was at `lyricTime`". The clock keeps
/// the readings since the last jump (a seek, a cut, a remix's own part) and fits a
/// straight line through them: `lyricTime = at + (clock - since) × rate`. The slope is the
/// version's speed (1 for the original, about 0.85 for a slowed upload), learned from the
/// readings once they span long enough, and otherwise the speed the title and length give.
///
/// A reading far from the line is a jump only when the source is exact (the player's own
/// time, recognition) or when a second reading agrees with it: heard words match a
/// repeated chorus at each of its places, and one stray match mustn't move the lyrics.
public struct SongClock: Sendable {
    public enum Source: String, Sendable {
        /// The player's time label ("1:23"): exact to its second.
        case playerTime
        /// Song recognition's match offset (Shazam).
        case recognition
        /// The progress bar: a few pixels' worth of the video.
        case progressBar
        /// A heard word matched with a line's first word, whose time the lyrics give.
        case lineStart
        /// Heard words matched with the lyrics, where only the line's start is known.
        case words
        /// The listener said which line is being sung.
        case tap

        /// How far off a reading from this source typically is, in seconds.
        public var sigma: TimeInterval {
            switch self {
            case .playerTime: 0.35
            case .recognition: 0.25
            case .progressBar: 1.0
            case .lineStart: 0.5
            case .words: 1.2
            case .tap: 0.8
            }
        }

        /// Exact enough to overrule heard words for a while.
        public var isPrecise: Bool { self == .playerTime || self == .recognition }

        /// One reading is enough to move the lyrics to a new place (a seek).
        var jumpsAlone: Bool { self == .playerTime || self == .recognition || self == .tap }
    }

    public struct Reading: Equatable, Sendable {
        public var clock: TimeInterval
        public var lyricTime: TimeInterval
        public var source: Source
        public var sigma: TimeInterval
        public init(clock: TimeInterval, lyricTime: TimeInterval, source: Source, sigma: TimeInterval? = nil) {
            self.clock = clock
            self.lyricTime = lyricTime
            self.source = source
            self.sigma = sigma ?? source.sigma
        }
        var weight: Double { 1 / max(0.05, sigma * sigma) }
    }

    public enum Event: Equatable, Sendable {
        /// The first reading: the song is placed.
        case placed
        /// It fits the line (how far off it was, signed: positive means the lyrics were behind).
        case agreed(TimeInterval)
        /// Far from the line: kept until another reading says the same.
        case waiting(TimeInterval)
        /// The song is somewhere else now (by this much).
        case jumped(TimeInterval)
    }

    /// The version's speed as known from outside (its title and length).
    public private(set) var baseRate: Double = 1
    /// The speed in use: learned from the readings, or `baseRate`.
    public private(set) var rate: Double = 1
    public private(set) var readings: [Reading] = []
    private var waiting: [Reading] = []
    /// Every reading since the last exact jump, kept across heard-word jumps: a slowed
    /// upload followed at 1× jumps again and again the same way, and only the whole run
    /// shows that the speed is wrong, not the place.
    private var history: [Reading] = []
    /// Far-off heard-word readings, kept as long as `history` (`waiting` forgets after 25 s,
    /// sooner than a slowed upload heard every 20 s or so shows its speed).
    private var far: [Reading] = []
    private var line: (clock: TimeInterval, lyricTime: TimeInterval)?

    /// Readings older than this (on the clock) no longer shape the line.
    public var memory: TimeInterval = 90
    /// A slope is learned only from readings this far apart.
    public var rateSpan: TimeInterval = 25
    /// A reading this far from the line, or `sigmas` of its own spread, is a jump candidate.
    public var minJump: TimeInterval = 2
    public var sigmas: Double = 3
    /// A waiting reading confirms a jump when another one lands within this of it.
    public var agreement: TimeInterval = 1.5

    public init() {}

    public var isPlaced: Bool { line != nil }

    public func lyricTime(atClock clock: TimeInterval) -> TimeInterval? {
        line.map { $0.lyricTime + (clock - $0.clock) * rate }
    }

    /// The version plays at `rate` against the lyrics' recording (from its title and length).
    public mutating func setBaseRate(_ newRate: Double) {
        guard abs(newRate - baseRate) > 0.001 else { return }
        baseRate = newRate
        refit()
    }

    /// Nothing moved from `clock` for `seconds` (a pause, a remix's own beat): the song
    /// carries on from where it stopped.
    public mutating func hold(from clock: TimeInterval, for seconds: TimeInterval) {
        guard seconds > 0 else { return }
        for i in readings.indices where readings[i].clock <= clock { readings[i].clock += seconds }
        for i in waiting.indices where waiting[i].clock <= clock { waiting[i].clock += seconds }
        for i in history.indices where history[i].clock <= clock { history[i].clock += seconds }
        for i in far.indices where far[i].clock <= clock { far[i].clock += seconds }
        if let l = line, l.clock <= clock { line = (l.clock + seconds, l.lyricTime) }
        refit()
    }

    /// Nothing moved for `seconds`, up to now (playback was paused).
    public mutating func hold(for seconds: TimeInterval) {
        hold(from: .infinity, for: seconds)
    }

    /// The lyrics' times are `delta` off this recording's (timed for another cut):
    /// every reading moves with them.
    public mutating func shift(by delta: TimeInterval) {
        guard delta != 0 else { return }
        for i in readings.indices { readings[i].lyricTime += delta }
        for i in waiting.indices { waiting[i].lyricTime += delta }
        for i in history.indices { history[i].lyricTime += delta }
        for i in far.indices { far[i].lyricTime += delta }
        refit()
    }

    /// Forget everything (another song, or the listener moved it by hand).
    public mutating func reset() {
        readings = []
        waiting = []
        history = []
        far = []
        line = nil
        rate = baseRate
    }

    @discardableResult
    public mutating func add(_ reading: Reading) -> Event {
        // Old readings stop shaping the line, but the newest few always stay: after a long
        // stretch with no readings (an instrumental, a quiet verse) the song is still placed.
        let fresh = readings.filter { $0.clock >= reading.clock - memory }
        readings = fresh.count >= 3 ? fresh : Array(readings.sorted { $0.clock < $1.clock }.suffix(3))
        waiting.removeAll { $0.clock < reading.clock - 25 }
        // The same reading again (heard-word windows overlap): it counts once, newest kept.
        readings.removeAll { $0.source == reading.source && abs($0.clock - reading.clock) < 0.3 }
        waiting.removeAll { $0.source == reading.source && abs($0.clock - reading.clock) < 0.3 }
        history.removeAll { $0.clock < reading.clock - memory || ($0.source == reading.source && abs($0.clock - reading.clock) < 0.3) }
        far.removeAll { $0.clock < reading.clock - memory || ($0.source == reading.source && abs($0.clock - reading.clock) < 0.3) }
        guard let predicted = lyricTime(atClock: reading.clock) else {
            readings = [reading]
            history = [reading]
            refit()
            return .placed
        }
        let error = reading.lyricTime - predicted
        if abs(error) <= max(minJump, sigmas * reading.sigma) {
            readings.append(reading)
            history.append(reading)
            refit()
            return .agreed(error)
        }
        // Far off, but the readings so far and this one lie on one line of another speed
        // (a slowed upload drifting away from 1×): the speed is wrong, not the place.
        let tolerance: (Reading) -> TimeInterval = { max(self.minJump, self.sigmas * $0.sigma) / 2 }
        if Self.isDrift(readings + [reading], baseRate: rate, tolerance: tolerance) {
            readings.append(reading)
            history.append(reading)
            refit()
            return .agreed(error)
        }
        // The same over the longer run: readings from before earlier heard-word jumps, and
        // the far-off ones since, all on one line of another speed (one stray chorus match
        // among them may be left out).
        if !reading.source.jumpsAlone, let run = driftRun(with: reading, tolerance: tolerance) {
            readings = run
            history = run
            waiting = []
            far = []
            refit()
            return .agreed(error)
        }
        // Far off. An exact source moves it at once; heard words need a second reading
        // that puts the song in the same new place.
        let confirming = waiting.filter {
            abs($0.clock - reading.clock) >= 1 && abs(($0.lyricTime + (reading.clock - $0.clock) * rate) - reading.lyricTime) <= agreement
        }
        if reading.source.jumpsAlone || !confirming.isEmpty {
            readings = confirming + [reading]
            history = reading.source.jumpsAlone ? readings : history + readings
            far = reading.source.jumpsAlone ? [] : far.filter { f in !readings.contains { $0.clock == f.clock } }
            waiting = []
            refit()
            return .jumped(error)
        }
        waiting.append(reading)
        far.append(reading)
        return .waiting(error)
    }

    /// `history`, `far` and `reading` (or all of them but one, never `reading`) when they
    /// drift away at another speed; nil otherwise.
    private func driftRun(with reading: Reading, tolerance: (Reading) -> TimeInterval) -> [Reading]? {
        var seen: [Reading] = []
        for r in (history + far).sorted(by: { $0.clock < $1.clock }) where !seen.contains(where: { $0.source == r.source && abs($0.clock - r.clock) < 0.3 }) {
            seen.append(r)
        }
        let all = seen + [reading]
        guard all.count > readings.count + 1, all.count >= 4 else { return nil }
        if Self.isDrift(all, baseRate: rate, tolerance: tolerance) { return all }
        guard all.count >= 5 else { return nil }
        for skip in seen.indices {
            var run = all
            run.remove(at: skip)
            if Self.isDrift(run, baseRate: rate, tolerance: tolerance) { return run }
        }
        return nil
    }

    /// Whether the readings (at least four, over 10 s or more) drift away at another speed
    /// rather than step to another place: a line of 0.7–1.4× passes near every one, and
    /// clearly nearer than two lines at `baseRate` with a step between them.
    static func isDrift(_ rs: [Reading], baseRate: Double, tolerance: (Reading) -> TimeInterval) -> Bool {
        let rs = rs.sorted { $0.clock < $1.clock }
        guard rs.count >= 4, let first = rs.first?.clock, let last = rs.last?.clock, last - first >= 10,
              let worst = worstResidual(rs, slope: nil) else { return false }
        guard rs.allSatisfy({ abs(residual($0, in: rs, slope: nil) ?? .infinity) <= tolerance($0) }) else { return false }
        // The best step: the readings before index k on one line, the rest on another.
        var step = Double.infinity
        for k in 1..<rs.count {
            let a = worstResidual(Array(rs[..<k]), slope: baseRate) ?? 0
            let b = worstResidual(Array(rs[k...]), slope: baseRate) ?? 0
            step = min(step, max(a, b))
        }
        return worst < step * 0.7
    }

    /// The weighted line through `rs`, with `slope` or the best one (kept to 0.7–1.4×).
    static func fitLine(_ rs: [Reading], slope fixed: Double?) -> (cx: Double, cy: Double, slope: Double)? {
        guard !rs.isEmpty else { return nil }
        let w = rs.map(\.weight)
        let total = w.reduce(0.0, +)
        let cx = zip(rs, w).reduce(0.0) { $0 + $1.0.clock * $1.1 } / total
        let cy = zip(rs, w).reduce(0.0) { $0 + $1.0.lyricTime * $1.1 } / total
        if let fixed { return (cx, cy, fixed) }
        var sxx = 0.0, sxy = 0.0
        for (r, wi) in zip(rs, w) {
            sxx += wi * (r.clock - cx) * (r.clock - cx)
            sxy += wi * (r.clock - cx) * (r.lyricTime - cy)
        }
        guard sxx > 0 else { return (cx, cy, 1) }
        let slope = sxy / sxx
        guard (0.7...1.4).contains(slope) else { return nil }
        return (cx, cy, slope)
    }

    static func residual(_ r: Reading, in rs: [Reading], slope: Double?) -> Double? {
        fitLine(rs, slope: slope).map { r.lyricTime - ($0.cy + (r.clock - $0.cx) * $0.slope) }
    }

    static func worstResidual(_ rs: [Reading], slope: Double?) -> Double? {
        guard let f = fitLine(rs, slope: slope) else { return nil }
        return rs.map { abs($0.lyricTime - (f.cy + ($0.clock - f.cx) * f.slope)) }.max()
    }

    /// The weighted straight line through the readings. Its slope is the version's speed
    /// once they span `rateSpan`, pulled toward `baseRate` and kept to 0.7–1.4×.
    private mutating func refit() {
        // No readings left (none yet, or all forgotten): keep the place, at the known speed.
        guard let base = Self.fitLine(readings, slope: baseRate) else { rate = baseRate; return }
        var slope = baseRate
        let span = (readings.map(\.clock).max() ?? 0) - (readings.map(\.clock).min() ?? 0)
        if span >= rateSpan, readings.count >= 4, let free = Self.fitLine(readings, slope: nil) {
            // A light pull toward the known speed, worth a few seconds' spread of readings.
            let w = readings.map(\.weight)
            let sxx = zip(readings, w).reduce(0.0) { $0 + $1.1 * ($1.0.clock - base.cx) * ($1.0.clock - base.cx) }
            let prior = 40.0
            let fitted = (free.slope * sxx + prior * baseRate) / (sxx + prior)
            // Only a clear difference counts (over 3%, and three times the slope's own
            // uncertainty: one precise reading at the end mustn't tilt rough words).
            let uncertainty = (1 / max(sxx, 1e-9)).squareRoot()
            let clear = abs(fitted - baseRate) >= max(0.03, 3 * uncertainty)
            slope = clear ? min(1.4, max(0.7, fitted)) : baseRate
        }
        rate = slope
        line = (base.cx, base.cy)
    }
}
