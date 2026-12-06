import Foundation

/// A YouTube video to play in Undersong's own player (YouTube's official embedded player).
struct EmbeddedVideo: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var channel: String
    var duration: Double
    var thumbnail: String
}

/// Finds videos to play through Undersong's backend, which asks the official YouTube Data
/// API (`/v1/search`). A pasted YouTube link is looked up by its id.
enum YouTubeSearch {
    private struct Answer: Decodable { var videos: [EmbeddedVideo] }

    /// The video id in a YouTube link: youtu.be/ID, watch?v=ID, /shorts/ID, /embed/ID, /live/ID.
    static func videoID(in text: String) -> String? {
        guard let match = text.firstMatch(of: #/(?:youtu\.be/|[?&]v=|/shorts/|/embed/|/live/)([A-Za-z0-9_-]{11})/#) else { return nil }
        return String(match.1)
    }

    enum Failure: Error { case notConfigured, busy, failed(Int) }

    static func find(_ text: String) async throws -> [EmbeddedVideo] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = CloudConfig.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("v1/search"), resolvingAgainstBaseURL: false) else { throw Failure.notConfigured }
        components.queryItems = [videoID(in: query).map { URLQueryItem(name: "id", value: $0) } ?? URLQueryItem(name: "q", value: query)]
        guard let url = components.url else { throw Failure.notConfigured }
        var request = URLRequest(url: url, timeoutInterval: 15)
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            print("[Undersong] video search: backend \(status)")
            throw status == 429 ? Failure.busy : Failure.failed(status)
        }
        return try JSONDecoder().decode(Answer.self, from: data).videos
    }
}
