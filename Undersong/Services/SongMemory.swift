import Foundation
import UndersongCore

/// What worked for a video or a song: which song it is, which copy of its lyrics (an
/// LRCLIB record), how that copy's timing lines up with the recording, and how long the
/// video is. Saved once the lyrics are confirmed (recognition or the sung words agree),
/// so the next play has everything at once instead of working it out again.
///
/// Kept on the phone, and (with "Share what works" on) on Undersong's server for anyone
/// who plays the same video or song. The server only keeps this pointer and the timing,
/// never lyric text: the words are always fetched from LRCLIB on the device.
struct SongMemory: Codable, Equatable {
    var identity: SongIdentity
    var recordID: Int?
    /// Seconds the lyrics' timing is shifted from the recording's (see `LyricsTracker.versionOffset`).
    var versionOffset: TimeInterval
    var videoLength: TimeInterval?
    var savedAt: Date
    /// The video's speed against the lyrics' recording (a slowed upload ≈ 0.85), learned
    /// from the singing: video entries only. Nil for 1×.
    var rate: Double? = nil
}

@MainActor
final class SongMemoryStore {
    private let defaults = SharedStore.defaults
    private let storageKey = "songMemory.v1"
    private var entries: [String: SongMemory]
    /// Keys already asked of the server this session, so a miss isn't asked again.
    private var askedRemotely: Set<String> = []
    private var lastShared: [String: SongMemory] = [:]

    init() {
        entries = (defaults.data(forKey: storageKey)).flatMap { try? JSONDecoder().decode([String: SongMemory].self, from: $0) } ?? [:]
    }

    /// A video, by its title as shown on screen.
    static func videoKey(_ title: String) -> String? {
        let t = TextNormalizer.normalize(title)
        return t.count >= 6 ? "t:" + String(t.prefix(180)) : nil
    }
    /// A song, by recognition's identity.
    static func songKey(_ identity: SongIdentity) -> String { "s:" + String(identity.stableKey.prefix(180)) }

    func local(_ key: String) -> SongMemory? { entries[key] }

    /// This phone's memory, else what other listeners confirmed (when sharing is on).
    func recall(_ key: String, shared: Bool) async -> SongMemory? {
        if let entry = entries[key] { return entry }
        guard shared, askedRemotely.insert(key).inserted, let remote = await Self.fetch(key) else { return nil }
        print("[Undersong] memory: \(remote.identity.title) remembered by other listeners for \(key.prefix(60))")
        entries[key] = remote
        persist()
        return remote
    }

    func remember(_ entry: SongMemory, for key: String, shared: Bool) {
        let old = entries[key]
        // A speed learned earlier for this copy stays until a new one is learned.
        var entry = entry
        if entry.rate == nil, let old, old.recordID == entry.recordID { entry.rate = old.rate }
        // Small refinements of the same copy aren't worth a write.
        let same = old.map { $0.identity.stableKey == entry.identity.stableKey && $0.recordID == entry.recordID
            && abs($0.versionOffset - entry.versionOffset) < 0.3 && $0.videoLength == entry.videoLength
            && Self.sameRate($0.rate, entry.rate) } ?? false
        if !same {
            entries[key] = entry
            if entries.count > 1000, let oldest = entries.min(by: { $0.value.savedAt < $1.value.savedAt })?.key {
                entries[oldest] = nil
            }
            persist()
            print("[Undersong] memory: saved \(entry.identity.title) (record \(entry.recordID.map(String.init) ?? "-"), offset \(String(format: "%.1f", entry.versionOffset)) s\(entry.rate.map { String(format: ", %.3fx", $0) } ?? "")) for \(key.prefix(60))")
        }
        guard shared else { return }
        // Once per session for the same finding: each listener's confirmation is a vote.
        if let last = lastShared[key], last.identity.stableKey == entry.identity.stableKey, last.recordID == entry.recordID,
           abs(last.versionOffset - entry.versionOffset) < 0.3, last.videoLength == entry.videoLength,
           Self.sameRate(last.rate, entry.rate) { return }
        lastShared[key] = entry
        Task { await Self.share(entry, for: key) }
    }

    /// A speed newly learned, or one that moved, is worth saving again.
    static func sameRate(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (x?, y?): abs(x - y) < 0.01
        default: b == nil
        }
    }

    func forget(_ key: String) {
        entries[key] = nil
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: storageKey) }
    }

    // MARK: Server

    private struct Wire: Codable {
        var title: String
        var artist: String
        var isrc: String?
        var duration: Double?
        var recordID: Int?
        var versionOffset: Double
        var videoLength: Double?
        var rate: Double?
    }

    private static func request(_ key: String) -> URLRequest? {
        guard let base = CloudConfig.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("v1/memory"), resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        return request
    }

    private static func fetch(_ key: String) async -> SongMemory? {
        guard let request = request(key),
              let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return nil }
        var identity = SongIdentity(title: wire.title, artist: wire.artist)
        identity.isrc = wire.isrc
        identity.duration = wire.duration
        return SongMemory(identity: identity, recordID: wire.recordID, versionOffset: wire.versionOffset,
                          videoLength: wire.videoLength, savedAt: .now,
                          rate: wire.rate.flatMap { (0.6...1.5).contains($0) ? $0 : nil })
    }

    private static func share(_ entry: SongMemory, for key: String) async {
        guard var request = request(key) else { return }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let wire = Wire(title: entry.identity.title, artist: entry.identity.artist, isrc: entry.identity.isrc,
                        duration: entry.identity.duration, recordID: entry.recordID,
                        versionOffset: entry.versionOffset, videoLength: entry.videoLength, rate: entry.rate)
        request.httpBody = try? JSONEncoder().encode(wire)
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 { print("[Undersong] memory: sharing failed (HTTP \(status))") }
    }
}
