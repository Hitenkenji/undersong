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

    func append(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        session.matchStreamingBuffer(buffer, at: time)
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
