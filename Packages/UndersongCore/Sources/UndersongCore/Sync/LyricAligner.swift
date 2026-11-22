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
                if let ws = word.start {
                    time = ws
                } else if let ls = line.start {
                    // Spread unsynced words evenly across the line (cap 6 s per line).
                    let span = min(6, max(0.5, (nextStart ?? ls + 4) - ls))
                    time = ls + span * Double(wi) / Double(max(1, words.count))
                } else {
                    time = nil
                }
                for t in TextNormalizer.tokens(word.text) {
                    tokens.append(Token(text: t, line: li, word: wi, time: time))
                }
            }
        }
        self.tokens = tokens
        self.lineCount = lines.count
    }

    /// Aligns a recent window of heard words (ideally ~10 s) against the full lyrics.
    /// `near` biases ties toward a lyric position (the current line) so repeated choruses
    /// resolve to the expected repetition. Returns nil when nothing meaningful matched.
    public func align(_ heard: [HeardWord], near: Int? = nil) -> AlignmentResult? {
        let h: [(String, TimeInterval)] = heard.flatMap { w in TextNormalizer.tokens(w.text).map { ($0, w.time) } }
        guard !h.isEmpty, !tokens.isEmpty else { return nil }

        let rows = h.count, cols = tokens.count
        let match = 3, partial = 1, mismatch = -2, gap = -1
        var score = [Int](repeating: 0, count: (rows + 1) * (cols + 1))
        var trace = [UInt8](repeating: 0, count: (rows + 1) * (cols + 1)) // 0 stop, 1 diag, 2 up, 3 left
        @inline(__always) func idx(_ i: Int, _ j: Int) -> Int { i * (cols + 1) + j }

        var best = 0, bestI = 0, bestJ = 0, bestDistance = Int.max
        for i in 1...rows {
            for j in 1...cols {
                let sim = TextNormalizer.similarity(h[i - 1].0, tokens[j - 1].text)
                let s = sim >= 0.999 ? match : (sim >= fuzzyThreshold ? partial : mismatch)
                let diag = score[idx(i - 1, j - 1)] + s
                let up = score[idx(i - 1, j)] + gap
                let left = score[idx(i, j - 1)] + gap
                var v = 0, t: UInt8 = 0
                if diag > v { v = diag; t = 1 }
                if up > v { v = up; t = 2 }
                if left > v { v = left; t = 3 }
                score[idx(i, j)] = v
                trace[idx(i, j)] = t
                let distance = near.map { abs(tokens[j - 1].line - $0) } ?? 0
                if v > best || (v == best && v > 0 && distance < bestDistance) {
                    best = v; bestI = i; bestJ = j; bestDistance = distance
                }
            }
        }
        guard best >= match * 2 else { return nil } // need at least ~2 solid words

        // Walk back to count matched heard words and find the last matched pair.
        var i = bestI, j = bestJ, matched = 0
        var last: (Int, Int)?
        while i > 0, j > 0, score[idx(i, j)] > 0 {
            switch trace[idx(i, j)] {
            case 1:
                if TextNormalizer.similarity(h[i - 1].0, tokens[j - 1].text) >= fuzzyThreshold {
                    matched += 1
                    if last == nil { last = (i - 1, j - 1) }
                }
                i -= 1; j -= 1
            case 2: i -= 1
            case 3: j -= 1
            default: i = 0
            }
        }
        guard let (hi, tj) = last else { return nil }
        let token = tokens[tj]
        return AlignmentResult(lineIndex: token.line,
                               wordIndex: token.word,
                               confidence: Double(matched) / Double(rows),
                               lyricTime: token.time,
                               heardAt: h[hi].1,
                               matchedWords: matched)
    }
}
