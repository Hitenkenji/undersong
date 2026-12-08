import Foundation

/// Lyrics an uploader pasted into a video's description (lyrical videos often have the
/// whole song there, under the credits). Read on the phone from the description it was
/// sent; never kept by Undersong's server.
public enum DescriptionLyrics {
    /// The longest run of lyric-looking lines, as plain (unsynced) lyrics, or nil when the
    /// description has no block of at least `minimumLines` such lines.
    public static func extract(_ description: String, minimumLines: Int = 8) -> Lyrics? {
        guard let block = block(in: description, minimumLines: minimumLines) else { return nil }
        let lyrics = LRCParser.plain(block.joined(separator: "\n"), source: .community)
        return lyrics.lines.filter({ !$0.text.isEmpty }).count >= minimumLines ? lyrics : nil
    }

    /// The lines of that block (stanza breaks kept as empty lines), or nil.
    public static func block(in description: String, minimumLines: Int = 8) -> [String]? {
        let lines = description.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var best: [String] = [], current: [String] = []
        var blanks = 0
        func close() {
            while current.last?.isEmpty == true { current.removeLast() }
            if current.filter({ !$0.isEmpty }).count > best.filter({ !$0.isEmpty }).count { best = current }
            current = []
            blanks = 0
        }
        for line in lines {
            // "Your Queries:", "Tags": search tags from here on, not a song.
            if isTagsHeading(line) { break }
            if line.isEmpty {
                // A blank line between verses stays in the block; two in a row end it.
                blanks += 1
                if blanks >= 3 { close() } else if !current.isEmpty { current.append("") }
                continue
            }
            if isHeading(line) {
                close()
            } else if isLyricLine(line) {
                blanks = 0
                current.append(line)
            } else {
                close()
            }
        }
        close()
        let sung = best.filter { !$0.isEmpty }
        guard sung.count >= minimumLines else { return nil }
        // A list of songs or names, one per line, isn't a song: lyrics repeat their words.
        let words = sung.flatMap { TextNormalizer.tokens($0) }
        guard words.count >= sung.count * 3, Double(Set(words).count) / Double(words.count) < 0.85 else { return nil }
        // Search tags one per line ("mufti x new bayan", "mufti x latest bayan"): most lines
        // start the same way, yet hardly any repeats whole, as a chorus does.
        let starts = sung.map { TextNormalizer.tokens($0).prefix(2).joined(separator: " ") }
        let commonest = Dictionary(grouping: starts, by: { $0 }).values.map(\.count).max() ?? 0
        let distinct = Set(sung.map { TextNormalizer.normalize($0) }).count
        if commonest * 2 >= sung.count, distinct * 5 >= sung.count * 4 { return nil }
        return best
    }

    static func isTagsHeading(_ line: String) -> Bool {
        line.range(of: #"^\W*(your\s+|related\s+|video\s+)?(quer(y|ies)|tags?|keywords?|searches|search\s+terms|topics?\s+covered)\s*([:：\-–—].*)?$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    static let boilerplate = try! NSRegularExpression(pattern:
        #"https?://|www\.|\.com\b|#|@|©|℗|\bsubscribe|\bfollow\b|\bclick\b|\bdownload\b|\bstream\b|\bavailable on\b|\bspotify\b|\binstagram\b|\bfacebook\b|\btwitter\b|\bcopyright\b|\ball rights\b|\blabel\b|\bpresents\b|\benjoy\b|\bwatch\b|\bplaylist\b|\bchannel\b|\bvideo\b|\baudio\b|\bunauthori[sz]ed\b|\bprohibited\b"#,
        options: [.caseInsensitive])

    /// Credits ("Singer: Udit Narayan", "Music - Anu Malik"), timestamps, hashtags, links.
    static func isLyricLine(_ line: String) -> Bool {
        guard line.count >= 3, line.count <= 90 else { return false }
        let range = NSRange(line.startIndex..., in: line)
        if boilerplate.firstMatch(in: line, range: range) != nil { return false }
        // "Singer : Kumar Sanu", "Music Director - Anu Malik": a label, then a name.
        if line.range(of: #"^[\p{L} ./&']{2,28}\s*[:：\-–—|]\s*\S"#, options: .regularExpression) != nil,
           line.range(of: #"\b(singers?|music|lyrics?|lyricist|composer|composed|director|producer|produced|starring|starcast|cast|film|movie|album|label|written|mix|mixed|master(ed|ing)?|arrang|programm|edit|dop|choreograph|credits?|song|track|artist|vocals?|genre|year|release)\b"#,
                          options: [.regularExpression, .caseInsensitive]) != nil { return false }
        if line.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression) != nil { return false }
        // "01. Tum Hi Ho - Arijit Singh": a numbered list, not a verse.
        if line.first?.isNumber == true { return false }
        if line.filter({ $0 == "," }).count >= 3 { return false }   // a tag list
        let letters = line.filter(\.isLetter).count
        return letters >= 3 && Double(letters) / Double(line.count) > 0.6
    }

    /// "LYRICS", "Lyrics:", "♪ Lyrics ♪": what comes after is the song.
    static func isHeading(_ line: String) -> Bool {
        line.range(of: #"^\W*(song\s+)?lyrics?\W*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The description with its lyric block taken out, for keeping a copy of the rest
    /// (song lists, credits) without the words of the song.
    public static func withoutLyrics(_ description: String) -> (text: String, removed: Bool) {
        guard let block = block(in: description) else { return (description, false) }
        let sung = Set(block.filter { !$0.isEmpty })
        let kept = description.components(separatedBy: "\n").filter { !sung.contains($0.trimmingCharacters(in: .whitespaces)) }
        return (kept.joined(separator: "\n"), true)
    }
}
