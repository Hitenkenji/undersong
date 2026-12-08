import Foundation

/// Writes down when each lyric line was sung in a version no lyrics site has timed (a
/// remix sings the original's lines in its own order, over its own beat), so the listener
/// can share that timing with LRCLIB and everyone after gets the remix in time.
///
/// Line starts are kept on the session clock; readings of the video's own clock (its
/// progress bar or time label) turn them into the video's time. A play that was paused or
/// skipped has two clocks at once and is never offered.
public struct VersionTimingRecorder: Sendable {
    public struct Line: Equatable, Sendable {
        public var text: String
        /// When the line started, on the session clock. Empty text ends the line before.
        public var clock: TimeInterval
    }

    public private(set) var lines: [Line] = []
    /// Video time minus session clock, one per reading of the video's clock.
    public private(set) var offsets: [TimeInterval] = []

    public init() {}

    /// The video was at `videoTime` when the session clock read `clock`.
    public mutating func noteVideoClock(_ videoTime: TimeInterval, at clock: TimeInterval) {
        offsets.append(videoTime - clock)
        if offsets.count > 2000 { offsets.removeFirst(offsets.count - 2000) }
    }

    /// A lyric line started at `clock`.
    public mutating func noteLine(_ text: String, at clock: TimeInterval) {
        let text = text.trimmingCharacters(in: .whitespaces)
        // When the words correct the placement, the line can start a moment before the one
        // written down last: the newer placement is the better one.
        while let last = lines.last, last.clock >= clock - 0.3 { lines.removeLast() }
        guard !(text.isEmpty && (lines.last?.text.isEmpty ?? true)) else { return }
        lines.append(Line(text: text, clock: clock))
    }

    /// Nothing from the lyrics is being sung from `clock` on (the remix's own part).
    public mutating func noteGap(at clock: TimeInterval) { noteLine("", at: clock) }

    static func median(_ values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    /// The video's clock against the session's, when its readings agree (no pause, no skip).
    public var offset: TimeInterval? {
        guard offsets.count >= 10, let mid = Self.median(offsets),
              let spread = Self.median(offsets.map { abs($0 - mid) }), spread < 0.6 else { return nil }
        // Readings far off (a misread bar) don't count, but most must agree.
        let near = offsets.filter { abs($0 - mid) < 2 }
        return Double(near.count) >= Double(offsets.count) * 0.9 ? mid : nil
    }

    /// The timing as LRC, when there's enough of it to be worth sharing: the video's clock
    /// known, at least `minimumLines` sung lines across most of a video `length` long.
    public func lrc(videoLength length: TimeInterval, minimumLines: Int = 12) -> String? {
        guard let offset, length > 30 else { return nil }
        var timed: [(time: TimeInterval, text: String)] = []
        for line in lines {
            let t = line.clock + offset
            guard t >= 0, t < length else { continue }
            if let last = timed.last, t <= last.time { continue }
            timed.append((t, line.text))
        }
        while timed.first?.text.isEmpty == true { timed.removeFirst() }
        while timed.last?.text.isEmpty == true { timed.removeLast() }
        let sung = timed.filter { !$0.text.isEmpty }
        guard sung.count >= minimumLines, let first = sung.first, let last = sung.last,
              last.time - first.time >= length * 0.4 else { return nil }
        return timed.map { "[\(Self.stamp($0.time))]\($0.text)" }.joined(separator: "\n")
    }

    /// "01:05.20"
    static func stamp(_ t: TimeInterval) -> String {
        let hundredths = Int((max(0, t) * 100).rounded())
        return String(format: "%02d:%02d.%02d", hundredths / 6000, (hundredths / 100) % 60, hundredths % 100)
    }
}
