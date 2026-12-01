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
        /// When the end of the matched sound was heard (session clock), for windowed
        /// matches; nil means "just now" (the streaming matcher).
        var heardAt: TimeInterval?
    }

    private var session = SHSession()
    /// The mic and the phone's own sound (screen reading) come in different formats, and
    /// from different threads: one stream at a time, restarted when the format changes.
    private let appendLock = NSRecursiveLock()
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
    /// Captions have no song to name: nothing is matched while this is on.
    var isOff: Bool {
        get { appendLock.lock(); defer { appendLock.unlock() }; return off }
        set { appendLock.lock(); off = newValue; appendLock.unlock() }
    }
    private var off = false
    private var generator: SHSignatureGenerator?
    private var generatorStart: TimeInterval = 0

    // MARK: Windows (the phone's own sound)

    /// The phone's sound comes in bursts with an uneven timeline, which the streaming
    /// matcher turns into signatures of invalid length (error 201). For it, keep the last
    /// 8 seconds and match them directly: first after 3.5 s of sound, then every 2.5 s
    /// until a match, then every 10 s to keep the timing.
    private var ring: [Float] = []
    private var ringFormat: AVAudioFormat?
    private var lastWindowMatch: TimeInterval = 0
    private var lastWindowFound: TimeInterval = -.infinity
    private var windowEnds: [ObjectIdentifier: TimeInterval] = [:]
    #if DEBUG
    /// Test plays (map building): where in the test sound each window ended, and whether to
    /// keep matching every 4 s for the whole play (UNDERSONG_SIM_SHAZAM_ALL=1).
    private var windowSimEnds: [ObjectIdentifier: Double] = [:]
    private static let matchAllWindows = SimulatedPlay.isOn && SimulatedPlay.environment["UNDERSONG_SIM_SHAZAM_ALL"] == "1"
    #endif

    func appendWindowed(_ buffer: AVAudioPCMBuffer) {
        appendLock.lock()
        defer { appendLock.unlock() }
        guard !off else { return }
        // The streaming matcher starts fresh when the mic comes back.
        lastFormat = nil
        expectedSampleTime = nil
        guard let channel = buffer.floatChannelData?[0] else { return }
        let rate = buffer.format.sampleRate
        if ringFormat != buffer.format { ring = []; ringFormat = buffer.format }
        ring.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let keep = Int(rate * 8)
        if ring.count > keep { ring.removeFirst(ring.count - keep) }
        let now = SessionClock.now
        var hop = now - lastWindowFound < 60 ? 10.0 : 2.5
        #if DEBUG
        if Self.matchAllWindows { hop = 4 }
        #endif
        guard Double(ring.count) / rate >= 3.5, now - lastWindowMatch >= hop,
              let format = ringFormat,
              let window = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(ring.count)),
              let out = window.floatChannelData?[0] else { return }
        lastWindowMatch = now
        window.frameLength = AVAudioFrameCount(ring.count)
        ring.withUnsafeBufferPointer { out.update(from: $0.baseAddress!, count: ring.count) }
        let generator = SHSignatureGenerator()
        do { try generator.append(window, at: nil) } catch {
            print("[Undersong] Shazam: couldn't use this sound (\(error))")
            return
        }
        let signature = generator.signature()
        windowEnds[ObjectIdentifier(signature)] = now
        if windowEnds.count > 20 { windowEnds.removeAll() }
        #if DEBUG
        if SimulatedPlay.isOn {
            windowSimEnds[ObjectIdentifier(signature)] = SimulatedPlay.elapsed
            if windowSimEnds.count > 20 { windowSimEnds.removeAll() }
        }
        #endif
        session.match(signature)
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        appendLock.lock()
        defer { appendLock.unlock() }
        guard !off else { return }
        ring = []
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
        appendLock.lock()
        let windowEnd = windowEnds.removeValue(forKey: ObjectIdentifier(match.querySignature))
        if windowEnd != nil { lastWindowFound = SessionClock.now }
        #if DEBUG
        let simEnd = windowSimEnds.removeValue(forKey: ObjectIdentifier(match.querySignature))
        #endif
        appendLock.unlock()
        #if DEBUG
        // For building remix maps: the window's start in the test sound against its place
        // in the original recording (matchOffset is where the window's start lines up).
        if let simEnd {
            let start = simEnd - match.querySignature.duration
            print("[Undersong] sim shazam: \(title) | \(item.isrc ?? "-") | offset \(String(format: "%.2f", item.matchOffset)) at \(String(format: "%.2f", start)) s (window \(String(format: "%.1f", match.querySignature.duration)) s, skew \(String(format: "%.4f", skew)))")
        }
        #endif
        // A windowed match: the signature starts at matchOffset in the song and lasts its
        // duration, so the song was there when its last sound was heard.
        let songTime = windowEnd != nil ? item.matchOffset + match.querySignature.duration : item.predictedCurrentMatchOffset
        if windowEnd != nil {
            print("[Undersong] Shazam window: offset \(String(format: "%.2f", item.matchOffset)) + \(String(format: "%.1f", match.querySignature.duration)) s; predicted \(String(format: "%.2f", item.predictedCurrentMatchOffset))")
        }
        onMatch?(Match(identity: identity,
                       songTime: songTime,
                       speed: 1 + skew,
                       artworkURL: item.artworkURL,
                       heardAt: windowEnd))
    }

    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: (any Error)?) {
        // An error (not just "no match") means the matcher couldn't use the sound at all.
        if let error { print("[Undersong] Shazam error: \(error) (signature \(String(format: "%.1f", signature.duration)) s)") }
        appendLock.lock()
        windowEnds.removeValue(forKey: ObjectIdentifier(signature))
        #if DEBUG
        if let simEnd = windowSimEnds.removeValue(forKey: ObjectIdentifier(signature)) {
            print("[Undersong] sim shazam: no match at \(String(format: "%.2f", simEnd - signature.duration)) s")
        }
        #endif
        appendLock.unlock()
        onNoMatch?()
    }
}
