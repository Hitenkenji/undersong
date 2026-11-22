import Foundation
import UndersongCore

/// Finds a mashup video's song list on YouTube: its chapters, or the timestamps in its
/// description. Reads the public watch page, so it needs no API key or backend.
enum YouTubeTimeline {
    /// For a title (from song recognition or the screen), or a shared link.
    static func find(title: String, artist: String, url: URL? = nil) async -> (videoID: String, timeline: MashupTimeline)? {
        var ids: [String] = []
        if let url, let id = videoID(from: url) { ids.append(id) }
        if ids.isEmpty {
            let query = artist.isEmpty || artist.lowercased() == "unknown" ? title : "\(title) \(artist)"
            ids = await search(query)
        }
        // The top results are usually the video itself and re-uploads with the same list.
        for id in ids.prefix(4) {
            if let timeline = await timeline(videoID: id) {
                print("[Undersong] mashup timeline from video \(id): \(timeline.entries.count) songs")
                return (id, timeline)
            }
        }
        print("[Undersong] mashup timeline: none found for \"\(title)\" (\(ids.count) videos checked)")
        return nil
    }

    static func videoID(from url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix("youtu.be") { return url.pathComponents.dropFirst().first }
        guard host.contains("youtube.com") else { return nil }
        if let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value { return v }
        let parts = url.pathComponents
        if let i = parts.firstIndex(where: { ["shorts", "live", "embed"].contains($0) }), i + 1 < parts.count { return parts[i + 1] }
        return nil
    }

    static func search(_ query: String) async -> [String] {
        var components = URLComponents(string: "https://www.youtube.com/results")
        components?.queryItems = [URLQueryItem(name: "search_query", value: query)]
        guard let url = components?.url, let page = await fetch(url) else { return [] }
        var ids: [String] = []
        for id in matches(of: #""videoId":"([A-Za-z0-9_-]{11})""#, in: page) where !ids.contains(id) { ids.append(id) }
        return ids
    }

    static func timeline(videoID: String) async -> MashupTimeline? {
        guard let url = URL(string: "https://www.youtube.com/watch?v=\(videoID)&hl=en"), let page = await fetch(url) else { return nil }
        // Description first: uploaders usually list every song there.
        if let raw = matches(of: #""shortDescription":"((?:[^"\\]|\\.)*)""#, in: page).first,
           let description = decodeJSONString(raw),
           let timeline = MashupTimeline.parse(description) {
            return timeline
        }
        // Then chapters: "chapterRenderer":{"title":{"simpleText":"…"},"timeRangeStartMillis":12000
        let chapterPattern = #""chapterRenderer":\{"title":\{"simpleText":"((?:[^"\\]|\\.)*)"\},"timeRangeStartMillis":(\d+)"#
        let chapters: [(title: String, start: TimeInterval)] = pairs(of: chapterPattern, in: page).compactMap { title, ms in
            guard let title = decodeJSONString(title), let ms = Double(ms) else { return nil }
            return (title, ms / 1000)
        }
        return MashupTimeline.fromChapters(chapters)
    }

    // MARK: - Plumbing

    private static func fetch(_ url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        // Skips the cookie consent page shown in some regions.
        request.setValue("CONSENT=YES+1; SOCS=CAI", forHTTPHeaderField: "Cookie")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func decodeJSONString(_ escaped: String) -> String? {
        guard let data = "\"\(escaped)\"".data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) as? String
    }

    private static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    private static func pairs(of pattern: String, in text: String) -> [(String, String)] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2)))
        }
    }
}
