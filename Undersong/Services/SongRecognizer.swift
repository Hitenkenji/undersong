import AVFoundation
import ShazamKit
import UndersongCore

/// Identifies the song from the shared mic buffers with ShazamKit (free with an Apple
/// developer account; enable the ShazamKit app service for the bundle ID).
final class SongRecognizer: NSObject, SHSessionDelegate {
    struct Match {
        var identity: SongIdentity
        /// Where in the original recording the audio is right now (seconds).
        var songTime: TimeInterval
        /// > 1 means the audio is sped up (a "sped up" TikTok edit), < 1 slowed.
        var speed: Double
        var artworkURL: URL?
    }

    private let session = SHSession()
    var onMatch: (@Sendable (Match) -> Void)?
    var onNoMatch: (@Sendable () -> Void)?

    override init() {
        super.init()
        session.delegate = self
    }

    /// Mashups: each part plays for only a few seconds, and the streaming matcher keeps
    /// hearing the whole mix. Also match short 5-second snippets on their own.
    var shortWindows = false
    private var generator: SHSignatureGenerator?
    private var generatorStart: TimeInterval = 0

    func append(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        session.matchStreamingBuffer(buffer, at: time)
        guard shortWindows else { generator = nil; return }
        let now = SessionClock.now
        if generator == nil {
            generator = SHSignatureGenerator()
            generatorStart = now
        }
        try? generator?.append(buffer, at: time)
        if now - generatorStart >= 5, let generator {
            self.generator = nil
            session.match(generator.signature())
        }
    }

    func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first, let title = item.title else { return }
        let identity = SongIdentity(title: title,
                                    artist: item.artist ?? "",
                                    isrc: item.isrc,
                                    appleMusicID: item.appleMusicID)
        let skew = Double(item.frequencySkew)
        onMatch?(Match(identity: identity,
                       songTime: item.predictedCurrentMatchOffset,
                       speed: 1 + skew,
                       artworkURL: item.artworkURL))
    }

    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: (any Error)?) {
        onNoMatch?()
    }
}
