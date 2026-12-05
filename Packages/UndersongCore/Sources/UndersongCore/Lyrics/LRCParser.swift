import Foundation

/// Parses LRC and enhanced-LRC (word-timed) lyrics, as served by LRCLIB or imported by users.
///
///     [00:12.34]Tere bina zindagi se
///     [00:15.00]<00:15.00>Koi <00:15.40>shikwa <00:16.10>to nahin
public enum LRCParser {
    public static func parse(_ text: String, source: LyricsSource = .community) -> Lyrics {
        var entries: [(TimeInterval, String)] = []
        var offset: TimeInterval = 0

        for rawLine in text.components(separatedBy: .newlines) {
            var line = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            if line.isEmpty { continue }

            // Metadata tags: [ar:..], [ti:..], [offset:+250]
            if let meta = metadataTag(line) {
                if meta.key == "offset", let ms = Double(meta.value) { offset = ms / 1000 }
                continue
            }

            var times: [TimeInterval] = []
            while line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                let tag = line[line.index(after: line.startIndex)..<close]
                guard let t = parseTimestamp(tag) else { break }
                times.append(t)
                line = line[line.index(after: close)...]
            }
            let body = String(line).trimmingCharacters(in: .whitespaces)
            if times.isEmpty {
                entries.append((-1, body)) // unsynced line
            } else {
                for t in times { entries.append((t, body)) }
            }
        }

        let synced = entries.contains { $0.0 >= 0 }
        if synced { entries = entries.filter { $0.0 >= 0 }.sorted { $0.0 < $1.0 } }

        var lines: [LyricLine] = []
        for (time, body) in entries {
            let (plain, words) = parseWords(body, offset: offset)
            // Instrumental gaps in LRC are blank timestamped lines; keep them as gap markers
            // only when synced, so the card can clear between verses.
            if plain.isEmpty && !synced { continue }
            lines.append(LyricLine(id: lines.count,
                                   start: time >= 0 ? max(0, time - offset) : nil,
                                   text: plain,
                                   words: words,
                                   source: source))
        }
        return Lyrics(lines: lines, source: source)
    }

    /// Parses "mm:ss.xx", "mm:ss:xx" or "mm:ss".
    static func parseTimestamp<S: StringProtocol>(_ s: S) -> TimeInterval? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 2, let minutes = Double(parts[0]) else { return nil }
        if parts.count == 2 {
            guard let seconds = Double(parts[1]) else { return nil }
            return minutes * 60 + seconds
        }
        guard parts.count == 3, let seconds = Double(parts[1]), let hundredths = Double("0." + parts[2]) else { return nil }
        return minutes * 60 + seconds + hundredths
    }

    private static func metadataTag(_ line: Substring) -> (key: String, value: String)? {
        guard line.hasPrefix("["), line.hasSuffix("]"), let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[line.index(after: line.startIndex)..<colon]
        guard !key.isEmpty, key.allSatisfy(\.isLetter) else { return nil }
        let value = line[line.index(after: colon)..<line.index(before: line.endIndex)]
        return (key.lowercased(), value.trimmingCharacters(in: .whitespaces))
    }

    /// Splits "<00:15.00>Koi <00:15.40>shikwa" into words with start times.
    private static func parseWords(_ body: String, offset: TimeInterval) -> (String, [LyricWord]) {
        guard body.contains("<") else {
            let words = body.split(whereSeparator: \.isWhitespace).map { LyricWord(text: String($0)) }
            return (body, words)
        }
        var words: [LyricWord] = []
        var pendingTime: TimeInterval?
        var rest = Substring(body)
        while !rest.isEmpty {
            if rest.hasPrefix("<"), let close = rest.firstIndex(of: ">"),
               let t = parseTimestamp(rest[rest.index(after: rest.startIndex)..<close]) {
                pendingTime = max(0, t - offset)
                rest = rest[rest.index(after: close)...]
                continue
            }
            let end = rest.firstIndex(of: "<") ?? rest.endIndex
            let chunk = rest[..<end]
            for (i, w) in chunk.split(whereSeparator: \.isWhitespace).enumerated() {
                words.append(LyricWord(text: String(w), start: i == 0 ? pendingTime : nil))
            }
            pendingTime = nil
            rest = rest[end...]
        }
        return (words.map(\.text).joined(separator: " "), words)
    }

    /// Builds lyrics from pasted plain text (no timings). The aligner adds timing later.
    public static func plain(_ text: String, source: LyricsSource = .user) -> Lyrics {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { LyricLine(id: $0.offset, start: nil, text: $0.element, source: source) }
        return Lyrics(lines: lines, source: source)
    }
}
