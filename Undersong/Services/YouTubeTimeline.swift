import Foundation
import UndersongCore

/// Finds a mashup video's song list on YouTube: the timestamps in its description
/// (which YouTube's chapters are made from).
///
/// Goes through Undersong's backend, which uses the official YouTube Data API (`/v1/video`).
/// Debug builds without a backend fall back to reading the public watch page, for testing
/// on a device only: YouTube's terms don't allow that in a shipped app.
enum YouTubeTimeline {
    /// For a title (from song recognition or the screen), or a shared link.
    struct Found {
        var videoID: String
        /// Songs with start times, when the video lists them.
        var timeline: MashupTimeline?
        /// Songs listed without times (preloaded so the singing can pick them out).
        var songs: [String] = []
    }

    static func find(title: String, artist: String, url: URL? = nil) async -> Found? {
        let linkID = url.flatMap(videoID(from:))
        if CloudConfig.baseURL != nil {
            let query = artist.isEmpty || artist.lowercased() == "unknown" ? title : "\(title) \(artist)"
            guard let video = await viaBackend(id: linkID, query: query) else { return nil }
            guard let timeline = MashupTimeline.parse(video.description) else {
                let songs = MashupTimeline.songList(in: video.description)
                print("[Undersong] mashup timeline: video \(video.id) lists no timed songs, \(songs.count) untimed")
                return songs.isEmpty ? nil : Found(videoID: video.id, timeline: nil, songs: songs)
            }
            print("[Undersong] mashup timeline from video \(video.id) (API): \(timeline.entries.count) songs")
            return Found(videoID: video.id, timeline: timeline)
        }
        #if DEBUG
        return await scrape(title: title, artist: artist, linkID: linkID)
        #else
        return nil
        #endif
    }

    struct Video: Decodable {
        var id: String
        var title: String
        var description: String
        var duration: Double?
        /// The uploader added captions (from YouTube's `contentDetails.caption`). Missing
        /// for lookups cached before this was asked.
        var captions: Bool?
        /// The server's cached copy left lyrics out of the description: ask again with
        /// `fresh` to read them.
        var lyricsOmitted: Bool?
    }

    static func viaBackend(id: String?, query: String, fresh: Bool = false) async -> Video? {
        guard let base = CloudConfig.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("v1/video"), resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = [id.map { URLQueryItem(name: "id", value: $0) } ?? URLQueryItem(name: "q", value: query)]
        if fresh { components.queryItems?.append(URLQueryItem(name: "fresh", value: "1")) }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            print("[Undersong] mashup timeline: backend \(status) \(String(data: data, encoding: .utf8)?.prefix(120) ?? "")")
            return nil
        }
        return try? JSONDecoder().decode(Video.self, from: data)
    }

    #if DEBUG
    /// Development only (see the type's comment).
    private static func scrape(title: String, artist: String, linkID: String?) async -> Found? {
        var ids: [String] = []
        if let linkID { ids.append(linkID) }
        if ids.isEmpty {
            let query = artist.isEmpty || artist.lowercased() == "unknown" ? title : "\(title) \(artist)"
            ids = await search(query)
        }
        // The top results are usually the video itself and re-uploads with the same list.
        var untimed: Found?
        for id in ids.prefix(4) {
            let (timeline, description) = await timeline(videoID: id)
            if let timeline {
                print("[Undersong] mashup timeline from video \(id) (DEBUG page read): \(timeline.entries.count) songs")
                return Found(videoID: id, timeline: timeline)
            }
            if untimed == nil, let description {
                let songs = MashupTimeline.songList(in: description)
                if !songs.isEmpty { untimed = Found(videoID: id, timeline: nil, songs: songs) }
            }
        }
        print("[Undersong] mashup timeline: none found for \"\(title)\" (\(min(ids.count, 4)) of \(ids.count) videos checked), untimed songs: \(untimed?.songs.count ?? 0)")
        return untimed
    }
    #endif

    static func videoID(from url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix("youtu.be") { return url.pathComponents.dropFirst().first }
        guard host.contains("youtube.com") else { return nil }
        if let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value { return v }
        let parts = url.pathComponents
        if let i = parts.firstIndex(where: { ["shorts", "live", "embed"].contains($0) }), i + 1 < parts.count { return parts[i + 1] }
        return nil
    }

    #if DEBUG
    static func search(_ query: String) async -> [String] {
        var components = URLComponents(string: "https://www.youtube.com/results")
        components?.queryItems = [URLQueryItem(name: "search_query", value: query)]
        guard let url = components?.url, let page = await fetch(url) else { return [] }
        var ids: [String] = []
        for id in matches(of: #""videoId":"([A-Za-z0-9_-]{11})""#, in: page) where !ids.contains(id) { ids.append(id) }
        return ids
    }

    static func timeline(videoID: String) async -> (MashupTimeline?, description: String?) {
        guard let url = URL(string: "https://www.youtube.com/watch?v=\(videoID)&hl=en"), let page = await fetch(url) else { return (nil, nil) }
        var text: String?
        // Description first: uploaders usually list every song there.
        if let raw = matches(of: #""shortDescription":"((?:[^"\\]|\\.)*)""#, in: page).first,
           let description = decodeJSONString(raw) {
            let timeline = MashupTimeline.parse(description)
            let flat = description.replacingOccurrences(of: "\n", with: " ⏎ ")
            print("[Undersong] video \(videoID) description (\(description.count) chars, \(timeline?.entries.count ?? 0) timed songs): \(flat.prefix(240))")
            if let timeline { return (timeline, description) }
            text = description
        }
        // Then chapters: "chapterRenderer":{"title":{"simpleText":"…"},"timeRangeStartMillis":12000
        let chapterPattern = #""chapterRenderer":\{"title":\{"simpleText":"((?:[^"\\]|\\.)*)"\},"timeRangeStartMillis":(\d+)"#
        let chapters: [(title: String, start: TimeInterval)] = pairs(of: chapterPattern, in: page).compactMap { title, ms in
            guard let title = decodeJSONString(title), let ms = Double(ms) else { return nil }
            return (title, ms / 1000)
        }
        if !chapters.isEmpty { print("[Undersong] video \(videoID): \(chapters.count) chapters") }
        return (MashupTimeline.fromChapters(chapters), text)
    }

    #endif

    // MARK: - Plumbing

    #if DEBUG
    private static func fetch(_ url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        // A desktop browser: the mobile site embeds its data differently.
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        // Skips the cookie consent page shown in some regions.
        request.setValue("CONSENT=YES+1; SOCS=CAI", forHTTPHeaderField: "Cookie")
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch {
            print("[Undersong] youtube page \(url.path): \(error.localizedDescription)")
            return nil
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let final = response.url?.host ?? "?"
        guard status == 200, var page = String(data: data, encoding: .utf8) else {
            print("[Undersong] youtube page \(url.path): HTTP \(status) from \(final), \(data.count) bytes")
            return nil
        }
        // m.youtube.com escapes its embedded JSON quotes as \x22.
        if page.contains("\\x22") { page = page.replacingOccurrences(of: "\\x22", with: "\"") }
        print("[Undersong] youtube page \(url.path): \(data.count) bytes from \(final), videoIds: \(page.components(separatedBy: "\"videoId\"").count - 1), description: \(page.contains("shortDescription"))")
        return page
    }
    #endif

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

/// Where Undersong's backend is (Info.plist, set at build time).
enum CloudConfig {
    static var baseURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "UndersongAPIBase") as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }
    static var token: String? {
        (Bundle.main.object(forInfoDictionaryKey: "UndersongAPIToken") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Reads a picture of a video's caption strip online (`POST /v1/ocr`, Google's text
/// reader), for scripts the iPhone's own reader can't read. The picture isn't kept.
enum CaptionReader {
    static func read(_ jpeg: Data, hints: [String]) async -> [String] {
        guard let base = CloudConfig.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("v1/ocr"), resolvingAgainstBaseURL: false) else { return [] }
        components.queryItems = [URLQueryItem(name: "hints", value: hints.joined(separator: ","))]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        request.httpBody = jpeg
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return [] }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            print("[Undersong] captions online: HTTP \(status) \(String(data: data, encoding: .utf8)?.prefix(100) ?? "")")
            return []
        }
        return body["lines"] as? [String] ?? []
    }
}
