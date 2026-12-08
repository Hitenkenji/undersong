import AVFoundation

/// Called on the audio thread, so every callback is @Sendable (not main-actor isolated).
///
/// One microphone tap shared by song identification (ShazamKit) and speech recognition.
///
/// iOS never lets an app hear audio another app is playing, so this listens through the
/// mic: great for speakers, cars and parties, silent with headphones. The session mixes
/// with other apps so Spotify or YouTube keep playing.
final class AudioListener {
    private let engine = AVAudioEngine()
    private var consumers: [@Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void] = []
    private(set) var isRunning = false
    /// Rough input level (0…1) for the listening orb and the "no music" auto-stop.
    var onLevel: (@Sendable (Float) -> Void)?
    /// True while another source (the phone's own sound) is used instead of the mic.
    var isSuppressed: (@Sendable () -> Bool)?

    /// true when a phone or FaceTime call (or another recorder) takes the mic away,
    /// false when iOS hands it back.
    var onInterruption: (@Sendable (_ began: Bool) -> Void)?
    private var interruptionObserver: NSObjectProtocol?
    private var configurationObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?

    var format: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    /// How long sound takes from the air to our buffers (hardware plus the I/O buffer).
    /// Song recognition can't see this, so it is added to its position.
    var inputLatency: TimeInterval {
        let session = AVAudioSession.sharedInstance()
        return min(0.3, max(0, session.inputLatency + session.ioBufferDuration))
    }

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                // iOS has already stopped the engine; let start() rebuild it later.
                self.engine.inputNode.removeTap(onBus: 0)
                self.engine.stop()
                self.isRunning = false
                self.onInterruption?(true)
            case .ended:
                self.onInterruption?(false)
            @unknown default:
                break
            }
        }
        // Getting into the car (CarPlay or its Bluetooth), or plugging headphones in, while
        // listening: iOS stops the engine for the new route, and the mic went quiet for good.
        // It starts again on the new route.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.restartForNewRoute()
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] _ in
            guard let self, self.isRunning else { return }
            Self.preferBuiltInMic()
        }
    }

    deinit {
        for observer in [interruptionObserver, configurationObserver, routeObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// The iPhone's own mic, whatever else is connected. A car's mic (CarPlay, or its
    /// hands-free Bluetooth) is made for calls: it cancels what the car's speakers play, so
    /// it never hears the song. A headset's mic is in the ear, away from the speakers.
    static func preferBuiltInMic() {
        let session = AVAudioSession.sharedInstance()
        guard session.currentRoute.inputs.first?.portType != .builtInMic,
              let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { return }
        do {
            try session.setPreferredInput(builtIn)
            print("[Undersong] mic: the iPhone's own, not \(session.currentRoute.inputs.first?.portName ?? "the route's")")
        } catch {
            print("[Undersong] mic: couldn't choose the iPhone's own: \(error)")
        }
    }

    private func restartForNewRoute() {
        guard isRunning else { return }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portName).joined(separator: ", ")
        print("[Undersong] mic: the sound route changed (now \(outputs)), starting again")
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        do {
            try start()
        } catch {
            // Tried again every few seconds, as after a call.
            print("[Undersong] mic: couldn't start again on the new route: \(error)")
            onInterruption?(true)
        }
    }

    func addConsumer(_ consumer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        consumers.append(consumer)
    }

    func removeAllConsumers() { consumers.removeAll() }

    func start() throws {
        guard !isRunning else { return }
        #if DEBUG
        // A scripted test of the app's own player, muted: the mic would hear only the room
        // (whoever is near the Mac), never the video, so it stays off.
        if Self.roomOnly {
            print("[Undersong] watch test, muted: the mic stays off (it would hear only the room)")
            isRunning = true
            return
        }
        #endif
        try activateSession()

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw ListenError.noMicrophone
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
            guard let self, self.isSuppressed?() != true else { return }
            for consumer in self.consumers { consumer(buffer, time) }
            if let onLevel = self.onLevel { onLevel(Self.level(of: buffer)) }
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    enum ListenError: LocalizedError {
        case noMicrophone
        case activation(underlying: NSError)

        /// Someone with higher priority (a phone or FaceTime call, or a recording app) has the mic.
        var isMicBusy: Bool {
            switch self {
            case .noMicrophone: true
            case .activation(let error):
                error.code == Int(AVAudioSession.ErrorCode.insufficientPriority.rawValue)
                    || error.code == Int(AVAudioSession.ErrorCode.cannotStartRecording.rawValue)
                    || error.code == Int(AVAudioSession.ErrorCode.isBusy.rawValue)
            }
        }

        var errorDescription: String? {
            switch self {
            case .noMicrophone:
                return "The microphone isn't available right now. Close other apps that are recording (or end a call) and try again."
            case .activation(let error):
                return "iOS wouldn't turn on the microphone (\(AudioListener.fourCC(error.code))). If another app is recording or you're on a call, stop it and try again."
            }
        }
    }

    /// Tries the best-quality setup first, then simpler ones. Some combinations are
    /// refused on certain devices/routes (for example measurement mode with Bluetooth).
    /// Every option keeps `.mixWithOthers`, so the user's music never stops.
    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        let attempts: [(AVAudioSession.Mode, AVAudioSession.CategoryOptions)] = [
            (.measurement, [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]),
            (.default, [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]),
            (.default, [.mixWithOthers, .defaultToSpeaker]),
            (.default, [.mixWithOthers]),
        ]
        var lastError: NSError?
        for (mode, options) in attempts {
            do {
                try session.setCategory(.playAndRecord, mode: mode, options: options)
                try session.setActive(true)
                Self.preferBuiltInMic()
                return
            } catch {
                lastError = error as NSError
                print("[Undersong] audio session attempt mode=\(mode.rawValue) options=\(options.rawValue) failed: \(error)")
                try? session.setActive(false)
            }
        }
        throw ListenError.activation(underlying: lastError ?? NSError(domain: "Undersong", code: -1))
    }

    /// Formats an OSStatus like 560557684 as its four-letter code ('!int').
    static func fourCC(_ code: Int) -> String {
        let n = UInt32(truncatingIfNeeded: code)
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((n >> $0) & 0xFF))) }
        let printable = chars.allSatisfy { $0.isASCII && !$0.isWhitespace || $0 == " " }
        return printable ? "code '\(String(chars))'" : "code \(code)"
    }

    #if DEBUG
    /// A simulated play's sound as the mic would hear it (UNDERSONG_SIM_INPUT=mic): the
    /// Simulator's own mic input isn't touched.
    func startSimulated() {
        guard !isRunning else { return }
        isRunning = true
        SimulatedPlay.micFeed = { [weak self] buffer, time in
            guard let self, self.isRunning, self.isSuppressed?() != true else { return }
            for consumer in self.consumers { consumer(buffer, time) }
            if let onLevel = self.onLevel { onLevel(Self.level(of: buffer)) }
        }
    }
    #endif

    #if DEBUG
    private static var roomOnly: Bool { SimulatedPlay.scriptedWatchPlaying && SimulatedPlay.watchMuted && !SimulatedPlay.feedsMic }
    #endif

    func stop() {
        guard isRunning else { return }
        #if DEBUG
        if Self.roomOnly {
            isRunning = false
            return
        }
        if SimulatedPlay.feedsMic {
            SimulatedPlay.micFeed = nil
            isRunning = false
            return
        }
        #endif
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 4) { sum += data[i] * data[i] }
        let rms = sqrt(sum / Float(n / 4))
        return min(1, rms * 8)
    }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }
}
