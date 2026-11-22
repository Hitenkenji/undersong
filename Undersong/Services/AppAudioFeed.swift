import AVFoundation
import UndersongCore

/// Feeds the iPhone's own sound, from screen reading (see `AppAudioPipe`), to song
/// recognition and the singing, in place of the mic while it's playing. Works during
/// calls, when iOS keeps the mic for the call, and with headphones.
final class AppAudioFeed: @unchecked Sendable {
    var onBuffer: (@Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void)?

    private let reader = AppAudioPipe.Reader()
    private let queue = DispatchQueue(label: "com.undersong.appaudio", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var flowing = false
    private var lastSound: TimeInterval = 0
    private var sampleTime: AVAudioFramePosition = 0
    private var fed = 0
    private var lastDiagnostics: TimeInterval = 0

    /// True while the phone is playing something audible through screen reading.
    var isFlowing: Bool { lock.withLock { flowing } }
    /// Set while an ad plays: its sound isn't the song, so nothing is passed on.
    var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }
    private var paused = false
    /// How old the sound is when it reaches recognition: ReplayKit's delivery plus the wait
    /// for the next read.
    var latency: TimeInterval { lock.withLock { delay } }
    private var delay: TimeInterval = 0.25

    func start() {
        lock.withLock {
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.poll() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        lock.withLock {
            timer?.cancel()
            timer = nil
            flowing = false
        }
    }

    private func poll() {
        let now = SessionClock.now
        if now - lastDiagnostics > 10 {
            lastDiagnostics = now
            print("[Undersong] phone sound check (flowing \(isFlowing)): \(reader.diagnostics)")
        }
        guard let age = reader.age, age < 1.5, let (samples, rate, restarted) = reader.read() else {
            setFlowing(lock.withLock { flowing } && now - lastSound < 3)
            return
        }
        if restarted { sampleTime = 0 }
        // The newest sample was written `age` ago; ReplayKit takes about 0.15 s to deliver it.
        let estimate = 0.15 + age
        lock.withLock { delay = delay * 0.8 + estimate * 0.2 }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        // Decide first whether this is real sound, so the mic and this never both feed
        // recognition (silence, a paused video, hands back to the mic after a few seconds).
        var sum: Float = 0
        for x in samples { let f = Float(x) / 32768; sum += f * f }
        let level = (sum / Float(max(1, samples.count))).squareRoot()
        if level > 0.003 { lastSound = now }
        setFlowing(now - lastSound < 3)
        guard isFlowing, !isPaused else { return }
        var start = 0
        while start < samples.count {
            let n = min(4096, samples.count - start)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                  let out = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(n)
            for i in 0..<n { out[i] = Float(samples[start + i]) / 32768 }
            onBuffer?(buffer, AVAudioTime(sampleTime: sampleTime, atRate: rate))
            sampleTime += AVAudioFramePosition(n)
            start += n
        }
        fed += 1
        if fed == 1 || fed % 300 == 0 {
            print("[Undersong] phone sound: \(samples.count) samples at \(Int(rate)) Hz, level \(String(format: "%.3f", level)), flowing \(isFlowing)")
        }
    }

    private func setFlowing(_ value: Bool) {
        let changed: Bool = lock.withLock {
            defer { flowing = value }
            return flowing != value
        }
        if changed { print("[Undersong] phone sound \(value ? "playing: using it instead of the mic" : "stopped")") }
    }
}
