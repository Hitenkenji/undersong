import AVFoundation
import UndersongCore

/// Test builds on the Mac's iPhone Simulator: plays a test video's sound and title into
/// the app exactly where screen reading would (the phone-sound pipe and the screen text in
/// the App Group, see `AppAudioPipe` and the broadcast extension), so the real app can be
/// run on a list of videos and scored from its log, with no phone.
///
/// Turned on by environment variables when the app is launched:
///   UNDERSONG_SIM_AUDIO   a file of 16-bit little-endian mono PCM (ffmpeg -f s16le -ac 1 -ar 16000)
///   UNDERSONG_SIM_RATE    its sample rate (default 16000)
///   UNDERSONG_SIM_TITLE   the video's title, as YouTube shows it under the player
///   UNDERSONG_SIM_CHANNEL the channel's handle, e.g. @farooqgotaudio (optional)
///   UNDERSONG_SIM_START   seconds of the file to skip (optional)
///   UNDERSONG_SIM_MODE    captions to caption the sound instead of following it as a song
///   UNDERSONG_SIM_ONLINE  0 to test with Recognise singing online off (it is on by default)
///   UNDERSONG_SIM_SHAZAM_ALL 1 to match song recognition every 4 s for the whole play and
///                         log "sim shazam: title | isrc | offset Y at T s" (for remix maps)
///   UNDERSONG_SIM_BAR     0 for no progress bar: for made-up sound under a real title, whose
///                         video (and length, which the app looks up) isn't this sound
///   UNDERSONG_SIM_INPUT   mic to give the sound to the app as the mic would (the Simulator's
///                         own mic isn't used), instead of as the phone's sound
///   UNDERSONG_SIM_GAIN    with mic: the sound's level (default 1; 0.05 is a voice across a room)
///   UNDERSONG_SIM_NOISE   with mic: hiss under it, its level (default 0; 0.003 a quiet room)
/// It prints "[Undersong] simulated play: done" a few seconds after the sound ends.
///
/// The Watch tab (the app's own YouTube player) is scripted the same way, streaming the
/// video, with no download:
///   UNDERSONG_WATCH_ID      a YouTube video id: opens Watch and plays it
///   UNDERSONG_WATCH_SECONDS stop once the video reaches this second (default: its end)
///   UNDERSONG_WATCH_START   start this many seconds in (optional)
///   UNDERSONG_WATCH_SEEKS   seeks to make, "at>to" in video seconds, comma-separated, e.g.
///                           "60>75,100>90" (at 60 s go to 75 s, at 100 s back to 90 s)
///   UNDERSONG_WATCH_SOUND   1 to play the video with its sound (muted by default)
///   UNDERSONG_WATCH_CC      the caption track to ask the player for (its documented
///                           cc_lang_pref), e.g. hi
///   UNDERSONG_WATCH_LEAVE   at this many seconds of video, go to the Listen tab: the video
///                           should play on in the small player (see PlayerDock), e.g. 40
///   UNDERSONG_SWITCH_TARGET translate into another language partway, "language@seconds"
///                           of video (or of the test sound), e.g. "es@60"
/// It logs "[Undersong] watch: seek a>b" for each, stops (logging the scorecard) and prints
/// "[Undersong] watch: done".
enum SimulatedPlay {
    #if DEBUG
    static let environment = ProcessInfo.processInfo.environment
    static var isOn: Bool { environment["UNDERSONG_SIM_AUDIO"] != nil }
    /// UNDERSONG_SIM_MODE=captions: the test sound is captioned, not followed as a song.
    static var captions: Bool { environment["UNDERSONG_SIM_MODE"] == "captions" }
    static var feedsMic: Bool { environment["UNDERSONG_SIM_INPUT"] == "mic" }
    /// Set by the mic (`AudioListener.startSimulated`) while it's on, with UNDERSONG_SIM_INPUT=mic.
    nonisolated(unsafe) static var micFeed: (@Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void)?
    static var watchID: String? { environment["UNDERSONG_WATCH_ID"].flatMap { $0.isEmpty ? nil : $0 } }
    static var watchSeconds: Double? { environment["UNDERSONG_WATCH_SECONDS"].flatMap(Double.init) }
    static var watchStart: Double { environment["UNDERSONG_WATCH_START"].flatMap(Double.init) ?? 0 }
    static var watchLeaveAt: Double? { environment["UNDERSONG_WATCH_LEAVE"].flatMap(Double.init) }
    /// The scripted video plays muted unless UNDERSONG_WATCH_SOUND=1.
    static var watchMuted: Bool { environment["UNDERSONG_WATCH_SOUND"] != "1" }
    /// The scripted video is playing now: not a video picked by hand afterwards in the same
    /// app (launched for a test on a phone, then used as usual).
    nonisolated(unsafe) static var scriptedWatchPlaying = false
    static var switchTarget: (language: SongLanguage, at: Double)? {
        guard let parts = environment["UNDERSONG_SWITCH_TARGET"]?.split(separator: "@"), parts.count == 2,
              let language = SongLanguage(rawValue: String(parts[0])), let at = Double(parts[1]) else { return nil }
        return (language, at)
    }
    static var watchSeeks: [(at: Double, to: Double)] {
        (environment["UNDERSONG_WATCH_SEEKS"] ?? "").split(separator: ",").compactMap { pair in
            let parts = pair.split(separator: ">").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }.sorted { $0.at < $1.at }
    }
    #else
    static let isOn = false
    static let watchID: String? = nil
    static let captions = false
    static let feedsMic = false
    static let elapsed: Double = -1
    #endif

    #if DEBUG
    /// Called on the main thread once the sound has ended (the app stops listening, which
    /// logs the play's scorecard).
    nonisolated(unsafe) static var onDone: (() -> Void)?
    /// When the test video's sound started, for timing what was shown against it.
    nonisolated(unsafe) static var startedAt: Date?
    /// Seconds into the test video's sound (-1 before it starts).
    static var elapsed: Double { startedAt.map { Date().timeIntervalSince($0) } ?? -1 }

    static func start() {
        guard let path = environment["UNDERSONG_SIM_AUDIO"], let title = environment["UNDERSONG_SIM_TITLE"],
              let audio = FileManager.default.contents(atPath: path), let pipe = AppAudioPipe.fileURL else {
            print("[Undersong] simulated play: missing UNDERSONG_SIM_AUDIO / UNDERSONG_SIM_TITLE, or the file")
            return
        }
        let rate = Double(environment["UNDERSONG_SIM_RATE"] ?? "") ?? 16000
        let skip = Int((Double(environment["UNDERSONG_SIM_START"] ?? "") ?? 0) * rate) * 2
        let samples = audio.dropFirst(min(audio.count, skip))
        let length = Double(samples.count / 2) / rate
        let channel = environment["UNDERSONG_SIM_CHANNEL"]
        let showsBar = environment["UNDERSONG_SIM_BAR"] != "0"
        print("[Undersong] simulated play: \"\(title)\", \(Int(length)) s of sound at \(Int(rate)) Hz")
        if feedsMic {
            feedMic(samples, rate: rate)
            return
        }

        let d = SharedStore.defaults
        FileManager.default.createFile(atPath: pipe.path, contents: nil)
        d.set(rate, forKey: AppAudioPipe.Key.sampleRate)
        d.set(Date().timeIntervalSince1970, forKey: AppAudioPipe.Key.generation)
        d.set(true, forKey: SharedStore.Key.screenReading)

        Thread.detachNewThread {
            guard let handle = try? FileHandle(forWritingTo: pipe) else { return }
            let started = Date()
            startedAt = started
            let bytesPerSecond = Int(rate) * 2
            var written = 0
            var lastScreen = -1.0
            while written < samples.count {
                let elapsed = Date().timeIntervalSince(started)
                // The sound, in real time, a tenth of a second at a time (as ReplayKit hands it over).
                let due = min(samples.count, Int(elapsed * Double(bytesPerSecond)) / 2 * 2)
                if due > written {
                    let start = samples.startIndex + written
                    try? handle.write(contentsOf: samples[start..<(samples.startIndex + due)])
                    written = due
                }
                let now = Date().timeIntervalSince1970
                d.set(now, forKey: SharedStore.Key.screenReadingBeat)
                // The bar several times a second, the screen's text about once a second.
                let bar = min(1, elapsed / max(length, 1))
                let step = 1.0 / 1179
                if showsBar, let data = try? JSONSerialization.data(withJSONObject: ["at": now, "bar": bar, "barStep": step, "barY": 0.262]) {
                    d.set(data, forKey: SharedStore.Key.screenBar)
                }
                if elapsed - lastScreen >= 1 {
                    lastScreen = elapsed
                    var items: [[String: Any]] = [
                        ["t": title, "x": 0.04, "y": 0.40, "w": 0.9, "h": 0.026],
                        ["t": "1.2M views  3y ago  ...more", "x": 0.04, "y": 0.45, "w": 0.6, "h": 0.016],
                    ]
                    if let channel { items.append(["t": channel, "x": 0.16, "y": 0.49, "w": 0.4, "h": 0.016]) }
                    var body: [String: Any] = ["at": now, "items": items, "landscape": false, "langs": ["hi-IN", "en-US"]]
                    if showsBar { body.merge(["bar": bar, "barStep": step, "barY": 0.262]) { $1 } }
                    if let data = try? JSONSerialization.data(withJSONObject: body) { d.set(data, forKey: SharedStore.Key.screenText) }
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            try? handle.close()
            print("[Undersong] simulated play: the sound ended")
            // Some seconds of silence, as when a video ends, then stop: long enough for the
            // reply to the last clip (sent once the sound stops, and up to 18 s long) to come
            // back and be shown, as it is when the app is left open after a video.
            Thread.sleep(forTimeInterval: 15)
            d.set(false, forKey: SharedStore.Key.screenReading)
            DispatchQueue.main.async {
                onDone?()
                print("[Undersong] simulated play: done")
            }
        }
    }

    /// The test sound given to the app as the mic would give it: float samples a tenth of a
    /// second at a time, in real time, at UNDERSONG_SIM_GAIN with UNDERSONG_SIM_NOISE of hiss,
    /// then 8 s of the hiss alone (a room after the talk ends), then stop.
    private static func feedMic(_ samples: Data, rate: Double) {
        let gain = Float(environment["UNDERSONG_SIM_GAIN"].flatMap(Double.init) ?? 1)
        let noise = Float(environment["UNDERSONG_SIM_NOISE"].flatMap(Double.init) ?? 0)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        SharedStore.defaults.set(false, forKey: SharedStore.Key.screenReading)
        var decoded = [Int16](repeating: 0, count: samples.count / 2)
        _ = decoded.withUnsafeMutableBytes { samples.copyBytes(to: $0) }
        let values = decoded
        print("[Undersong] simulated play: as the mic hears it, gain \(gain), hiss \(noise)")
        Thread.detachNewThread {
            // The session opens the mic a moment after the play starts.
            var waited = 0.0
            while micFeed == nil, waited < 30 {
                Thread.sleep(forTimeInterval: 0.05)
                waited += 0.05
            }
            let started = Date()
            startedAt = started
            let total = values.count + Int(8 * rate)
            let chunk = max(1, Int(rate / 10))
            var written = 0
            var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
            var announced = false
            while written < total {
                let due = min(total, Int(Date().timeIntervalSince(started) * rate))
                while due - written >= chunk || (due == total && written < total) {
                    let n = min(chunk, total - written)
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                          let out = buffer.floatChannelData?[0] else { break }
                    buffer.frameLength = AVAudioFrameCount(n)
                    for i in 0..<n {
                        // Uniform hiss with the level asked for (its RMS).
                        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                        let hiss = Float(Int64(bitPattern: seed) >> 11) / Float(1 << 52) * noise * 1.732
                        let k = written + i
                        let sound = k < values.count ? Float(values[k]) / 32768 * gain : 0
                        out[i] = sound + hiss
                    }
                    micFeed?(buffer, AVAudioTime(sampleTime: AVAudioFramePosition(written), atRate: rate))
                    written += n
                    if !announced, written >= values.count {
                        announced = true
                        print("[Undersong] simulated play: the sound ended")
                    }
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            DispatchQueue.main.async {
                onDone?()
                print("[Undersong] simulated play: done")
            }
        }
    }
    #endif
}
