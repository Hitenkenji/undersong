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

    private var session = SHSession()
    /// The mic and the phone's own sound (screen reading) come in different formats, and
    /// from different threads: one stream at a time, restarted when the format changes.
    private let appendLock = NSLock()
    private var lastFormat: AVAudioFormat?
    /// Where the last buffer ended, to notice gaps: a matcher fed a broken timeline makes
    /// signatures of impossible lengths ("signature duration is outside the valid range").
    private var expectedSampleTime: AVAudioFramePosition?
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
        appendLock.lock()
        defer { appendLock.unlock() }
        let rate = buffer.format.sampleRate
        var restart = false
        if let lastFormat, lastFormat != buffer.format {
            print("[Undersong] Shazam: audio now \(Int(rate)) Hz, restarting the matcher")
            restart = true
        } else if time.isSampleTimeValid, let expected = expectedSampleTime,
                  abs(time.sampleTime - expected) > AVAudioFramePosition(rate * 0.3) {
            print("[Undersong] Shazam: gap of \(String(format: "%.1f", Double(time.sampleTime - expected) / rate)) s in the sound, restarting the matcher")
            restart = true
        }
        if restart {
            session = SHSession()
            session.delegate = self
            generator = nil
        }
        lastFormat = buffer.format
        expectedSampleTime = time.isSampleTimeValid ? time.sampleTime + AVAudioFramePosition(buffer.frameLength) : nil
        session.matchStreamingBuffer(buffer, at: time.isSampleTimeValid ? time : nil)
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
        // An error (not just "no match") means the matcher couldn't use the sound at all.
        if let error { print("[Undersong] Shazam error: \(error) (signature \(String(format: "%.1f", signature.duration)) s)") }
        onNoMatch?()
    }
}
