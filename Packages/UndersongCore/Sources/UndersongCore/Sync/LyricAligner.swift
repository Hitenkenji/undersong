import Foundation

/// A word the speech recogniser heard, with the time it was heard on the playback clock
/// (seconds since listening started, or song position if a player reported one).
public struct HeardWord: Hashable, Sendable {
    public var text: String
    public var time: TimeInterval
    public init(text: String, time: TimeInterval) {
        self.text = text
        self.time = time
    }
}

public struct AlignmentResult: Equatable, Sendable {
    /// Line the most recent matched word belongs to.
    public var lineIndex: Int
    /// Word within that line.
    public var wordIndex: Int
    /// Fraction (0…1) of heard words that matched the lyrics.
    public var confidence: Double
    /// For synced lyrics: where in the *original recording's* timeline the listener is
    /// right now (at `heardAt`). Compare with the running clock to detect cuts and jumps.
    public var lyricTime: TimeInterval?
    /// Clock time of the last matched heard word.
    public var heardAt: TimeInterval
    public var matchedWords: Int
    /// `lyricTime` rests on the lyrics' own times (a line's first word, a timed word),
    /// not on words spread across a line.
    public var exactTime: Bool = false
    /// Line the earliest matched word belongs to: the words heard span this line to
    /// `lineIndex`. A repeated part is only another place of this one when all of those
    /// lines are repeated there too.
    public var firstLineIndex: Int? = nil
    /// How well the same words fit anywhere else in the lyrics (8 s or more away), as a
    /// share of this fit: near 1 when the words could as well be another place, whatever
    /// the lines look like (a hook split into lines differently there).
    public var rivalShare: Double = 0
    /// How many matched words are in the line of the last one: one word of a new line at
    /// the window's edge may be a look-alike.
    public var lastLineWords: Int = 0
    /// The line and word of the earliest matched word: where the words heard begin.
    public var firstMatchedLine: Int? = nil
    public var firstMatchedWord: Int? = nil
    /// When the earliest matched word was heard.
    public var firstHeardAt: TimeInterval? = nil
    /// The lyric words from the earliest matched one to the last, both counted: how far the
    /// heard words are spread out over the lyrics (after a pause, words may be skipped).
    public var spannedWords: Int? = nil
}

/// Lines up what the microphone hears with published lyrics using local (Smith–Waterman)
/// alignment over normalised words, with fuzzy word matching so recogniser spelling
/// differences ("mohabat" vs "mohabbat", ی vs ي) still count.
///
/// Because the alignment is *local*, it finds the right place even when the audio starts
/// mid-song (a 15-second Reel), skips a verse (radio edit) or repeats a chorus.
public struct LyricAligner: Sendable {
    struct Token {
        let text: String
        let line: Int
        let word: Int
        let time: TimeInterval?
        /// The time is the lyrics' own (a line's start or a timed word), not a spread guess.
        let exact: Bool
    }

    private let tokens: [Token]
    public let lineCount: Int

    /// Minimum similarity for two words to count as the same word.
    public var fuzzyThreshold = 0.72

    public init(lyrics: Lyrics) {
        var tokens: [Token] = []
        let lines = lyrics.lines
        for (li, line) in lines.enumerated() {
            let nextStart = lines[(li + 1)...].lazy.compactMap(\.start).first
            let words = line.words.isEmpty ? [LyricWord(text: line.text)] : line.words
            for (wi, word) in words.enumerated() {
                let time: TimeInterval?
                var exact = false
                if let ws = word.start {
                    time = ws
                    exact = true
                } else if let ls = line.start {
                    exact = wi == 0
                    // Spread unsynced words evenly across the line (cap 6 s per line).
                    let span = min(6, max(0.5, (nextStart ?? ls + 4) - ls))
                    time = ls + span * Double(wi) / Double(max(1, words.count))
                } else {
                    time = nil
                }
                for (ti, t) in TextNormalizer.tokens(word.text).enumerated() {
                    tokens.append(Token(text: t, line: li, word: wi, time: time, exact: exact && ti == 0))
                }
            }
        }
        self.tokens = tokens
        self.lineCount = lines.count
    }

    /// Aligns a recent window of heard words (ideally ~10 s) against the full lyrics.
    /// `near` biases ties toward a lyric position (the current line) so repeated choruses
    /// resolve to the expected repetition. `rate` is the version's speed against the lyrics
    /// (0.87 for a slowed upload): heard seconds after a line's first word are that many
    /// seconds of song. `skipAfterPause`: after a silence that long between two heard
    /// words (a reciter's pause, a clip that heard nothing), the next word may match up to
    /// `maxSkip` lyric words further on at no cost: the words between went unheard.
    /// Returns nil when nothing meaningful matched.
    public func align(_ heard: [HeardWord], near: Int? = nil, rate: Double = 1,
                      skipAfterPause: TimeInterval? = nil, maxSkip: Int = 60) -> AlignmentResult? {
        let h: [(String, TimeInterval)] = heard.flatMap { w in TextNormalizer.tokens(w.text).map { ($0, w.time) } }
        guard !h.isEmpty, !tokens.isEmpty else { return nil }

        let rows = h.count, cols = tokens.count
        let match = 3, partial = 1, mismatch = -2, gap = -1
        var score = [Int](repeating: 0, count: (rows + 1) * (cols + 1))
        var trace = [UInt8](repeating: 0, count: (rows + 1) * (cols + 1)) // 0 stop, 1 diag, 2 up, 3 left
        // For a diagonal step after a pause: the lyric column it came from, when not j - 1.
        var skippedFrom: [Int: Int] = [:]
        @inline(__always) func idx(_ i: Int, _ j: Int) -> Int { i * (cols + 1) + j }

        // A pause just before one of the last three heard words: the next one that matches
        // may be further on (the first after a pause is often misheard).
        let pauseBefore: [Bool] = (0..<rows).map { i in i > 0 && skipAfterPause.map { h[i].1 - h[i - 1].1 >= $0 } == true }
        var best = 0, bestI = 0, bestJ = 0, bestDistance = Int.max
        for i in 1...rows {
            let afterPause = (max(0, i - 3)..<i).contains { pauseBefore[$0] }
            for j in 1...cols {
                let sim = TextNormalizer.similarity(h[i - 1].0, tokens[j - 1].text)
                let s = sim >= 0.999 ? match : (sim >= fuzzyThreshold ? partial : mismatch)
                var from = j - 1, base = score[idx(i - 1, j - 1)]
                if afterPause, s > 0 {
                    for k in max(0, j - 1 - maxSkip)..<(j - 1) where score[idx(i - 1, k)] > base {
                        base = score[idx(i - 1, k)]
                        from = k
                    }
                }
                let diag = base + s
                let up = score[idx(i - 1, j)] + gap
                let left = score[idx(i, j - 1)] + gap
                var v = 0, t: UInt8 = 0
                if diag > v { v = diag; t = 1 }
                if up > v { v = up; t = 2 }
                if left > v { v = left; t = 3 }
                score[idx(i, j)] = v
                trace[idx(i, j)] = t
                if t == 1, from != j - 1 { skippedFrom[idx(i, j)] = from }
                let distance = near.map { abs(tokens[j - 1].line - $0) } ?? 0
                if v > best || (v == best && v > 0 && distance < bestDistance) {
                    best = v; bestI = i; bestJ = j; bestDistance = distance
                }
            }
        }
        guard best >= match * 2 else { return nil } // need at least ~2 solid words
        // The best fit ending anywhere else: tokens more than 8 s (or, untimed, 3 lines) away.
        let bestToken = tokens[bestJ - 1]
        func farAway(_ t: Token) -> Bool {
            if let a = t.time, let b = bestToken.time { return abs(a - b) > 8 }
            return abs(t.line - bestToken.line) >= 3
        }
        var rival = 0
        for j in 1...cols where farAway(tokens[j - 1]) {
            for i in 1...rows where score[idx(i, j)] > rival { rival = score[idx(i, j)] }
        }

        // Walk back to count matched heard words and find the last matched pair.
        var i = bestI, j = bestJ, matched = 0
        var last: (Int, Int)?
        var earliest: Int?
        var earliestHeard: TimeInterval?
        // Matched words per line: a line counts as heard with two of its words, not one
        // look-alike at the window's edge.
        var perLine: [Int: Int] = [:]
        // Matched words whose lyric time is exact (a line's first word), newest first:
        // lyric time minus the time it was heard.
        var anchors: [(heard: TimeInterval, lyric: TimeInterval)] = []
        while i > 0, j > 0, score[idx(i, j)] > 0 {
            switch trace[idx(i, j)] {
            case 1:
                if TextNormalizer.similarity(h[i - 1].0, tokens[j - 1].text) >= fuzzyThreshold {
                    matched += 1
                    if last == nil { last = (i - 1, j - 1) }
                    earliest = j - 1
                    earliestHeard = h[i - 1].1
                    perLine[tokens[j - 1].line, default: 0] += 1
                    if tokens[j - 1].exact, let t = tokens[j - 1].time { anchors.append((h[i - 1].1, t)) }
                }
                let from = skippedFrom[idx(i, j)] ?? j - 1
                i -= 1; j = from
            case 2: i -= 1
            case 3: j -= 1
            default: i = 0
            }
        }
        guard let (hi, tj) = last else { return nil }
        let firstLine = perLine.filter { $0.value >= 2 }.keys.min().map { min($0, tokens[tj].line) }
        let token = tokens[tj]
        // A line's later words have only a guessed time (spread across the whole line, which
        // often ends well after the singing does), so when the run holds a line's first word
        // the position comes from those: up to the three newest within 12 s of the last word.
        var lyricTime = token.time
        var exactTime = token.exact
        // Where each anchor puts the last word: its line start plus the heard time since, at the version's speed.
        let placed = anchors.filter { h[hi].1 - $0.heard <= 12 }.prefix(3).map { $0.lyric + (h[hi].1 - $0.heard) * rate }.sorted()
        if !token.exact, !placed.isEmpty {
            lyricTime = placed[placed.count / 2]
            exactTime = true
        }
        return AlignmentResult(lineIndex: token.line,
                               wordIndex: token.word,
                               confidence: Double(matched) / Double(rows),
                               lyricTime: lyricTime,
                               heardAt: h[hi].1,
                               matchedWords: matched,
                               exactTime: exactTime,
                               firstLineIndex: firstLine,
                               rivalShare: Double(rival) / Double(best),
                               lastLineWords: perLine[token.line] ?? 0,
                               firstMatchedLine: earliest.map { tokens[$0].line },
                               firstMatchedWord: earliest.map { tokens[$0].word },
                               firstHeardAt: earliestHeard,
                               spannedWords: earliest.map { tj - $0 + 1 })
    }
}

public extension LyricAligner {
    /// Every place in the lyrics the heard words fit equally: the result's own time, and the
    /// same moment in each other run of lines with the same text as the run the words
    /// spanned (a chorus sung three times). One place when the run isn't repeated, or
    /// when the words reached into a line that isn't. Sorted by time.
    static func occurrences(of result: AlignmentResult, in lyrics: Lyrics) -> [TimeInterval] {
        guard let time = result.lyricTime, lyrics.lines.indices.contains(result.lineIndex),
              let start = lyrics.lines[result.lineIndex].start else { return result.lyricTime.map { [$0] } ?? [] }
        func key(_ i: Int) -> String { TextNormalizer.normalize(lyrics.lines[i].text) }
        guard !key(result.lineIndex).isEmpty else { return [time] }
        // Lines sung alike fit the same heard words: the same words spelled a little
        // differently, or the hook with one extra word ("ho") at its start or end. A word
        // changed ("verse one", "verse two") is a different line.
        func alike(_ i: Int, _ j: Int) -> Bool {
            let a = key(i), b = key(j)
            if a == b { return true }
            let x = TextNormalizer.tokens(a), y = TextNormalizer.tokens(b)
            guard !x.isEmpty, !y.isEmpty else { return false }
            func same(_ p: ArraySlice<String>, _ q: ArraySlice<String>) -> Bool {
                p.count == q.count && zip(p, q).allSatisfy { TextNormalizer.similarity($0, $1) >= 0.72 }
            }
            if x.count == y.count { return same(x[...], y[...]) }
            let (short, long) = x.count < y.count ? (x, y) : (y, x)
            guard long.count == short.count + 1, short.count >= 2 else { return false }
            return same(short[...], long.dropLast()) || same(short[...], long.dropFirst())
        }
        let into = time - start
        // The run of lines the words spanned, blank lines left out.
        let first = min(result.firstLineIndex ?? result.lineIndex, result.lineIndex)
        let span = result.lineIndex - first
        let places = lyrics.lines.indices.filter { i in
            guard i - span >= 0 else { return false }
            return (0...span).allSatisfy { k in alike(i - k, result.lineIndex - k) }
        }.compactMap { lyrics.lines[$0].start.map { $0 + into } }
        return places.isEmpty ? [time] : places.sorted()
    }

    /// A repeated part (a chorus sung three times) matches each of its places equally: of
    /// the places (see `occurrences`), the time nearest `predicted`, where the song's clock
    /// puts it. With `aheadOnly` (a remix, whose cuts skip forward) the nearest one not
    /// more than `slack` behind it, when there is one. The result's own time when the
    /// part isn't repeated.
    static func nearestOccurrence(of result: AlignmentResult, in lyrics: Lyrics, near predicted: TimeInterval,
                                  aheadOnly: Bool = false, slack: TimeInterval = 4) -> TimeInterval? {
        let places = occurrences(of: result, in: lyrics)
        let nearest: ([TimeInterval]) -> TimeInterval? = { $0.min { abs($0 - predicted) < abs($1 - predicted) } }
        if aheadOnly, let ahead = nearest(places.filter { $0 >= predicted - slack }) { return ahead }
        return nearest(places) ?? result.lyricTime
    }
}
