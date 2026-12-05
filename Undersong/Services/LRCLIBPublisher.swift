import CryptoKit
import Foundation
import UndersongCore

/// Shares a version's timing with LRCLIB, the free lyrics library, when the listener taps
/// Share: anyone who plays that video afterwards gets its lyrics in time. Only the song's
/// name, the video's length and the timed lines are sent, straight from the phone to
/// LRCLIB; Undersong's own server never sees or keeps them.
///
/// LRCLIB asks a publisher to solve a small proof-of-work first (see lrclib.net/docs):
/// a number that, after the challenge's prefix, hashes (SHA-256) to at most its target.
enum LRCLIBPublisher {
    struct Submission: Equatable, Sendable {
        var trackName: String
        var artistName: String
        var albumName: String
        var duration: TimeInterval
        var syncedLyrics: String
    }

    enum Failure: Error { case challenge, unsolved, rejected(Int) }

    static let base = URL(string: "https://lrclib.net/api")!

    static func publish(_ submission: Submission) async throws {
        let challenge = try await requestChallenge()
        guard let nonce = await Task.detached(priority: .utility, operation: { solve(prefix: challenge.prefix, target: challenge.target) }).value
        else { throw Failure.unsolved }
        let plain = submission.syncedLyrics.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"^\[[0-9:.]+\]"#, with: "", options: .regularExpression) }
            .joined(separator: "\n")
        let body: [String: Any] = [
            "trackName": submission.trackName, "artistName": submission.artistName, "albumName": submission.albumName,
            "duration": Int(submission.duration.rounded()), "plainLyrics": plain, "syncedLyrics": submission.syncedLyrics,
        ]
        var request = URLRequest(url: base.appendingPathComponent("publish"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(LRCLIBClient().userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("\(challenge.prefix):\(nonce)", forHTTPHeaderField: "X-Publish-Token")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let status = ((try await URLSession.shared.data(for: request)).1 as? HTTPURLResponse)?.statusCode ?? 0
        print("[Undersong] share timing: LRCLIB answered HTTP \(status) for \(submission.trackName)")
        guard status == 201 || status == 200 else { throw Failure.rejected(status) }
    }

    private static func requestChallenge() async throws -> (prefix: String, target: String) {
        var request = URLRequest(url: base.appendingPathComponent("request-challenge"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(LRCLIBClient().userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let prefix = json["prefix"] as? String, let target = json["target"] as? String else { throw Failure.challenge }
        return (prefix, target)
    }

    /// The first number from 0 up whose SHA-256 after `prefix` is at most `target` (hex).
    static func solve(prefix: String, target: String, limit: Int = 200_000_000) -> String? {
        let goal = bytes(fromHex: target)
        guard goal.count == 32 else { return nil }
        for nonce in 0..<limit {
            if nonce % 1_000_000 == 0, Task.isCancelled { return nil }
            let digest = SHA256.hash(data: Data((prefix + String(nonce)).utf8))
            if atMost(Array(digest), goal) { return String(nonce) }
        }
        return nil
    }

    static func atMost(_ hash: [UInt8], _ target: [UInt8]) -> Bool {
        for (h, t) in zip(hash, target) where h != t { return h < t }
        return true
    }

    static func bytes(fromHex hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var chars = Array(hex)
        if chars.count % 2 == 1 { chars.insert("0", at: 0) }
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let b = UInt8(String(chars[i...i + 1]), radix: 16) else { return [] }
            out.append(b)
        }
        return out
    }
}
