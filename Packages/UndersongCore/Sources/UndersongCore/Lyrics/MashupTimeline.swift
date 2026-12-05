import Foundation

/// The songs of a mashup video and where each starts, read from its description or
/// chapters ("0:00 Tujhe Dekha To", "Humko Humise Chura Lo (1:27)").
///
/// Song recognition often knows the mashup video itself and where in it we are. With
/// this timeline that position says which song is being sung and which comes next.
public struct MashupTimeline: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// Seconds into the video.
        public var start: TimeInterval
        /// Where this part ends, when the list says ("Song: (0:22 - 1:05)").
        public var end: TimeInterval?
        public var title: String
        public init(start: TimeInterval, end: TimeInterval? = nil, title: String) {
            self.start = start
            self.end = end
            self.title = title
        }
        /// Songs to look up for this entry, likeliest first.
        public var candidates: [SongIdentity] {
            let parsed = MediaTitleParser.parse(title).candidates
            return parsed.isEmpty ? [SongIdentity(title: title, artist: "")] : parsed
        }
    }

    public var entries: [Entry]

    public init(entries: [Entry]) {
        self.entries = entries.sorted { $0.start < $1.start }
    }

    /// The entry playing `t` seconds into the video, and its index.
    public func entry(at t: TimeInterval) -> (index: Int, entry: Entry)? {
        guard let i = entries.lastIndex(where: { $0.start <= t + 0.5 }) else { return nil }
        return (i, entries[i])
    }

    /// Chapters as YouTube lists them (title and start).
    public static func fromChapters(_ chapters: [(title: String, start: TimeInterval)]) -> MashupTimeline? {
        let entries = chapters.compactMap { c -> Entry? in
            let title = cleanTitle(c.title)
            return title.isEmpty || isNoise(title) ? nil : Entry(start: c.start, title: title)
        }
        return entries.count >= 2 ? MashupTimeline(entries: entries) : nil
    }

    /// Reads a timeline from free text such as a video description. Needs at least two
    /// timed songs, otherwise returns nil.
    public static func parse(_ text: String) -> MashupTimeline? {
        var entries: [Entry] = []
        for rawLine in text.components(separatedBy: .newlines) {
            // Times written as links ("[00:22](https://www.youtube.com/watch?t=22s)") are just times.
            let line = rawLine.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: #"\[(\d{1,2}(?::\d{2}){1,2})\]\([^)\s]*\)"#, with: "$1", options: .regularExpression)
            let stamps = timestamps(in: line)
            guard !stamps.isEmpty else { continue }

            // "Pehli Baar Dil Yun Beqarar Hua Hai: (00:22 - 01:05), (06:44 - 07:06)": the song
            // first, then every part of the video it's sung in.
            if let parts = ranges(in: line, stamps: stamps) {
                let title = cleanTitle(String(line[..<stamps[0].range.lowerBound]))
                if !title.isEmpty, !isNoise(title) {
                    for part in parts { entries.append(Entry(start: part.start, end: part.end, title: title)) }
                    continue
                }
            }

            // "Includes "Aaja Maiya" (3:21) and "Are Re Are" (6:44)": each quoted title
            // takes the time written right after it.
            let quoted = quotedTitles(in: line)
            if !quoted.isEmpty {
                for q in quoted {
                    // A time right after the title is its own; otherwise it starts where
                    // the line's section does ("0:01 - 1:26: … "Ladki Nahin Hai"").
                    let own = stamps.first { stamp in
                        stamp.range.lowerBound >= q.range.upperBound
                            && line[q.range.upperBound..<stamp.range.lowerBound].allSatisfy { " ([-–:,".contains($0) }
                    }
                    var start = own?.seconds ?? stamps[0].seconds
                    if own == nil, let last = entries.last, last.start > start { start = last.start }
                    let title = cleanTitle(q.text)
                    if !title.isEmpty { entries.append(Entry(start: start, title: title)) }
                }
                continue
            }

            // "0:00 Song - Artist", "Song 1:27", "02. Song (1:27)": the line minus its times.
            var title = line
            for stamp in stamps.reversed() { title.replaceSubrange(stamp.range, with: " ") }
            title = cleanTitle(title)
            guard !title.isEmpty, !isNoise(title) else { continue }
            entries.append(Entry(start: stamps[0].seconds, title: title))
        }
        // Keep one entry per start time and drop exact repeats.
        var seen = Set<String>()
        entries = entries.filter { seen.insert("\(Int($0.start))|\(TextNormalizer.normalize($0.title))").inserted }
        return entries.count >= 2 ? MashupTimeline(entries: entries) : nil
    }

    /// Songs listed without times ("1. Tujhe Dekha To", "• Pyar Aaya – Kumar Sanu",
    /// "Songs: A, B, C"). Needs three or more. Used when a mashup's description names its
    /// songs but not when each starts.
    public static func songList(in text: String) -> [String] {
        var songs: [String] = []
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        for line in lines {
            guard line.range(of: #"^(?:\d{1,2}[.)]|[•·*▶►➤→✓✔♪♫🎵🎶-])\s*\S"#, options: .regularExpression) != nil else { continue }
            let title = cleanTitle(line)
            if title.count >= 3, title.count <= 70, !isNoise(title), title.range(of: "http") == nil { songs.append(title) }
        }
        if songs.count < 3, let line = lines.first(where: { $0.lowercased().hasPrefix("songs") || $0.lowercased().hasPrefix("tracklist") }),
           let colon = line.firstIndex(of: ":") {
            songs = line[line.index(after: colon)...].components(separatedBy: CharacterSet(charactersIn: ",|/"))
                .map(cleanTitle).filter { $0.count >= 3 && !isNoise($0) }
        }
        var seen = Set<String>()
        songs = songs.filter { seen.insert(TextNormalizer.normalize($0)).inserted }
        return songs.count >= 3 ? songs : []
    }

    // MARK: - Pieces

    struct Stamp { var range: Range<String.Index>; var seconds: TimeInterval }

    static func timestamps(in line: String) -> [Stamp] {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\d:])(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?![\d:])"#) else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let range = Range(m.range, in: line) else { return nil }
            func group(_ i: Int) -> Double? {
                let r = m.range(at: i)
                return r.location == NSNotFound ? nil : Double(ns.substring(with: r))
            }
            guard let minutes = group(2), let seconds = group(3), seconds < 60 else { return nil }
            let hours = group(1) ?? 0
            return Stamp(range: range, seconds: hours * 3600 + minutes * 60 + seconds)
        }
    }

    /// The line's times as "start - end" pairs, when that's all they are and nothing but
    /// brackets and commas follow the last one. Nil otherwise.
    static func ranges(in line: String, stamps: [Stamp]) -> [(start: TimeInterval, end: TimeInterval)]? {
        guard stamps.count >= 2, stamps.count % 2 == 0 else { return nil }
        func between(_ a: Stamp, _ b: Stamp) -> String { String(line[a.range.upperBound..<b.range.lowerBound]) }
        var parts: [(start: TimeInterval, end: TimeInterval)] = []
        for i in stride(from: 0, to: stamps.count, by: 2) {
            let dash = between(stamps[i], stamps[i + 1]).trimmingCharacters(in: CharacterSet(charactersIn: " ()[]"))
            guard ["-", "–", "—", "~", "to"].contains(dash.lowercased()), stamps[i + 1].seconds > stamps[i].seconds else { return nil }
            if i + 2 < stamps.count {
                let gap = between(stamps[i + 1], stamps[i + 2]).trimmingCharacters(in: CharacterSet(charactersIn: " ()[],;&|"))
                guard gap.isEmpty || gap.lowercased() == "and" else { return nil }
            }
            parts.append((stamps[i].seconds, stamps[i + 1].seconds))
        }
        let rest = line[stamps[stamps.count - 1].range.upperBound...]
        guard rest.allSatisfy({ " ()[],;.".contains($0) }) else { return nil }
        return parts
    }

    static func quotedTitles(in line: String) -> [(text: String, range: Range<String.Index>)] {
        guard let regex = try? NSRegularExpression(pattern: #"["“”]([^"“”]{2,80})["“”]"#) else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let whole = Range(m.range, in: line) else { return nil }
            return (ns.substring(with: m.range(at: 1)), whole)
        }
    }

    static func cleanTitle(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"["“”]"#, with: " ", options: .regularExpression)
        // Leading list markers and separators: "•", "1.", "02)", "-", "–", ":".
        s = s.replacingOccurrences(of: #"^[\s•·*▶►➤→\-–—:|.,)(\[\]]+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^\d{1,2}[.)]\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\(\s*\)|\[\s*\]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[\s•·\-–—:|,.(\[]+$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func isNoise(_ title: String) -> Bool {
        let t = title.lowercased()
        if t.count < 2 { return true }
        let words = ["intro", "outro", "start", "end", "credits", "subscribe", "timestamps", "tracklist", "song list", "chapters"]
        return words.contains(t) || t.hasPrefix("http") || t.allSatisfy { !$0.isLetter }
    }
}
