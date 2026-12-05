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
    /// When the phone last played something audible (0: never). Pausing the video goes
    /// silent at once, so this marks the moment playback stopped.
    var lastSoundAt: TimeInterval { lock.withLock { lastSound } }
    /// Set while an ad plays: its sound isn't the song, so nothing is passed on.
    var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }
    private var paused = false
    /// Set while the mic gets a turn (the phone's sound isn't being recognised): nothing
    /// is passed on, and the mic isn't held back.
    var isYielding: Bool {
        get { lock.withLock { yielding } }
        set { lock.withLock { yielding = newValue } }
    }
    private var yielding = false
    /// True when the phone's sound is what recognition hears now.
    var isFeeding: Bool { lock.withLock { flowing && !yielding } }
    private var recent: [Int16] = []
    private var lastDump: TimeInterval = 0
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
        // Song recognition needs a timeline that only moves forward: after a gap (skipped
        // backlog, an ad, the mic's turn) jump ahead by the time that passed, never back.
        let wallStart = AVAudioFramePosition(max(0, now - age - Double(samples.count) / rate) * rate)
        if restarted || wallStart - sampleTime > AVAudioFramePosition(rate * 0.25) { sampleTime = max(sampleTime, wallStart) }
        // The newest sample was written `age` ago; ReplayKit takes about 0.15 s to deliver it.
        let estimate = 0.15 + age
        lock.withLock { delay = delay * 0.8 + estimate * 0.2 }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        // Decide first whether this is real sound, so the mic and this never both feed
        // recognition (silence, a paused video, hands back to the mic after a few seconds).
        var sum: Float = 0
        for x in samples { let f = Float(x) / 32768; sum += f * f }
        let level = (sum / Float(max(1, samples.count))).squareRoot()
        // A paused video is digital silence (well under this); a quiet talk, or the hush of
        // a recording between sentences, is over it. (At 0.003, a soft-spoken lecture kept
        // dropping back to the mic for up to 30 s at a time; at 0.0008, quiet speakers
        // recorded at home still did, for a second each time, and their words were lost.)
        if level > Self.soundLevel { lock.withLock { lastSound = now } }
        setFlowing(now - lastSound < 3)
        if isFlowing { keepForChecks(samples, rate: rate, now: now) }
        guard isFlowing, !isPaused, !isYielding else { return }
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

    /// Every 10 s, logs what the sound looks like (music has a low zero-crossing rate;
    /// sound read with the wrong byte order or rate looks like loud noise). Debug builds
    /// also save the last 10 s as a WAV file in the app's Documents, to listen to.
    private func keepForChecks(_ samples: [Int16], rate: Double, now: TimeInterval) {
        recent += samples
        let keep = Int(rate * 10)
        if recent.count > keep { recent.removeFirst(recent.count - keep) }
        guard now - lastDump > 10, recent.count >= keep / 2 else { return }
        lastDump = now
        var sum: Double = 0, crossings = 0, clipped = 0, peak: Int32 = 0
        for i in recent.indices {
            let x = Int32(recent[i])
            sum += Double(x * x)
            peak = max(peak, abs(x))
            if abs(x) >= 32_000 { clipped += 1 }
            if i > 0, (recent[i - 1] < 0) != (recent[i] < 0) { crossings += 1 }
        }
        let n = Double(recent.count)
        print("[Undersong] phone sound shape: rms \(String(format: "%.3f", (sum / n).squareRoot() / 32768)), peak \(String(format: "%.2f", Double(peak) / 32768)), zero crossings \(String(format: "%.3f", Double(crossings) / n)) per sample, clipped \(String(format: "%.4f", Double(clipped) / n)), \(Int(rate)) Hz")
        #if DEBUG
        if let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("phone-sound.wav") {
            try? Self.wav(recent, rate: Int(rate)).write(to: url)
        }
        #endif
    }

    private static func wav(_ samples: [Int16], rate: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        samples.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        return d
    }

    static let soundLevel: Float = 0.0003

    private func setFlowing(_ value: Bool) {
        let changed: Bool = lock.withLock {
            defer { flowing = value }
            return flowing != value
        }
        if changed { print("[Undersong] phone sound \(value ? "playing: using it instead of the mic" : "stopped")") }
    }
}
