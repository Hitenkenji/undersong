import Foundation

/// Whisper's prompt for talk (captions): what was just said, so a clip is heard as the next
/// words of it (a name spelled the same way again, a sentence carried on), after the names
/// and phrases of a talk on the deen when there's room. The server keeps the first 400
/// characters of a prompt (UTF-16, as JavaScript counts them), so the vocabulary is
/// shortened to make room for what was said, never the other way round.
public enum TalkPrompt {
    public static let limit = 400
    /// What was said: its last 160 characters at most, from the start of a word.
    public static let saidLimit = 160

    public static func make(vocabulary: String?, said lines: [String]) -> String? {
        let said = tail(lines.joined(separator: " "), atMost: saidLimit)
        var parts: [String] = []
        if let vocabulary, !vocabulary.isEmpty {
            let room = limit - said.utf16.count - (said.isEmpty ? 0 : 1)
            let kept = head(vocabulary, atMost: room)
            if !kept.isEmpty { parts.append(kept) }
        }
        if !said.isEmpty { parts.append(said) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The end of `text`, its spaces and line breaks made single spaces, in at most `limit`
    /// UTF-16 units, starting at a word.
    static func tail(_ text: String, atMost limit: Int) -> String {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard text.utf16.count > limit else { return text }
        var count = 0
        var start = text.endIndex
        for index in text.indices.reversed() {
            let size = text[index].utf16.count
            guard count + size <= limit else { break }
            count += size
            start = index
        }
        var kept = text[start...]
        if start > text.startIndex, !text[text.index(before: start)].isWhitespace {
            // Begun inside a word: from the next one.
            guard let space = kept.firstIndex(where: \.isWhitespace) else { return "" }
            kept = kept[kept.index(after: space)...]
        }
        return String(kept)
    }

    /// The start of a list ("a, b, c" or "a، b، c") in at most `limit` UTF-16 units, ending
    /// with a whole item.
    static func head(_ list: String, atMost limit: Int) -> String {
        guard limit > 0 else { return "" }
        guard list.utf16.count > limit else { return list }
        var count = 0
        var end = list.startIndex
        for index in list.indices {
            let size = list[index].utf16.count
            guard count + size <= limit else { break }
            count += size
            end = list.index(after: index)
        }
        let part = list[..<end]
        if end < list.endIndex, list[end] == "," || list[end] == "،" { return String(part) }
        guard let comma = part.lastIndex(where: { $0 == "," || $0 == "،" }) else { return "" }
        return String(part[..<comma])
    }
}
