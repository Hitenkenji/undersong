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

    var format: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    func addConsumer(_ consumer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        consumers.append(consumer)
    }

    func removeAllConsumers() { consumers.removeAll() }

    func start() throws {
        guard !isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement,
                                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
            guard let self else { return }
            for consumer in self.consumers { consumer(buffer, time) }
            if let onLevel = self.onLevel { onLevel(Self.level(of: buffer)) }
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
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
