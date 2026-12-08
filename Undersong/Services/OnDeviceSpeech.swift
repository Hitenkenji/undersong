import AVFoundation
import Speech
import UndersongCore

#if compiler(>=6.2)
/// iOS 26's on-device speech recognition (SpeechAnalyzer). Unlike `SFSpeechRecognizer`
/// it runs on the iPhone for more languages (after a one-time model download), keeps
/// going without the one-minute request limit, and copes better with music behind the
/// voice. `LiveTranscriber` uses it when it supports the song's language.
@available(iOS 26.0, *)
final class OnDeviceSpeech: @unchecked Sendable {
    /// Words heard, each with its time on the session clock.
    var onWords: (@Sendable ([HeardWord], _ final: Bool) -> Void)?

    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var resultsTask: Task<Void, Never>?
    private var startedAt: TimeInterval = 0
    private let lock = NSLock()
    private var fed = 0

    /// A locale both supported and usable here, preferring the full transcriber and then
    /// the dictation model.
    static func locale(for identifier: String) async -> (Locale, useDictation: Bool)? {
        let wanted = Locale(identifier: identifier)
        // Only the same language: never a fallback to another one (English, say).
        func same(_ l: Locale) -> Bool { l.language.languageCode == wanted.language.languageCode }
        if SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: wanted), same(l) { return (l, false) }
        if let l = await DictationTranscriber.supportedLocale(equivalentTo: wanted), same(l) { return (l, true) }
        return nil
    }

    /// Starts listening. Downloads the language's model the first time (a few minutes,
    /// once). Returns false if the language can't be recognised on this iPhone.
    func start(localeIdentifier: String) async -> Bool {
        guard let (locale, dictation) = await Self.locale(for: localeIdentifier) else {
            print("[Undersong] on-device speech: \(localeIdentifier) not supported")
            return false
        }
        let module: any SpeechModule
        let results: AsyncThrowingStream<(text: String, start: Double, end: Double, final: Bool), Error>
        if dictation {
            let t = DictationTranscriber(locale: locale, preset: .timeIndexedLongDictation)
            module = t
            results = Self.stream(t.results) { (String($0.text.characters), $0.range.start.seconds, $0.range.end.seconds, $0.isFinal) }
        } else {
            let t = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
            module = t
            results = Self.stream(t.results) { (String($0.text.characters), $0.range.start.seconds, $0.range.end.seconds, $0.isFinal) }
        }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                print("[Undersong] on-device speech: downloading the \(locale.identifier) model")
                try await request.downloadAndInstall()
            }
        } catch {
            print("[Undersong] on-device speech: model download failed: \(error.localizedDescription)")
            return false
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { return false }
        let analyzer = SpeechAnalyzer(modules: [module])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            print("[Undersong] on-device speech: start failed: \(error.localizedDescription)")
            return false
        }
        lock.withLock {
            self.analyzer = analyzer
            self.input = continuation
            self.format = format
            self.converter = nil
            self.startedAt = SessionClock.now
        }
        let origin = startedAt
        print("[Undersong] on-device speech started (\(locale.identifier), \(dictation ? "dictation" : "transcriber") model)")
        resultsTask = Task { [weak self] in
            do {
                var count = 0
                for try await r in results {
                    count += 1
                    if count <= 3 || count % 50 == 0 { print("[Undersong] on-device speech result \(count)\(r.final ? " (final)" : ""): \(r.text.prefix(60))") }
                    let words = Self.words(r.text, from: origin + r.start, to: origin + max(r.end, r.start))
                    if !words.isEmpty { self?.onWords?(words, r.final) }
                }
            } catch {
                print("[Undersong] on-device speech ended: \(error.localizedDescription)")
            }
        }
        return true
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let (input, format) = lock.withLock({ self.input.map { ($0, self.format) } }), let format else { return }
        if buffer.format == format {
            input.yield(AnalyzerInput(buffer: buffer))
            return
        }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
        fed += 1
        if fed == 1 || fed == 200 {
            print("[Undersong] on-device speech fed \(fed) buffers: \(buffer.format.sampleRate) Hz → \(format.sampleRate) Hz, \(out.frameLength) frames, error \(error?.localizedDescription ?? "none")")
        }
    }

    func stop() {
        let (analyzer, input) = lock.withLock { () -> (SpeechAnalyzer?, AsyncStream<AnalyzerInput>.Continuation?) in
            defer { self.analyzer = nil; self.input = nil }
            return (self.analyzer, self.input)
        }
        input?.finish()
        resultsTask?.cancel()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
    }

    /// Spreads a result's words over its time range.
    static func words(_ text: String, from start: TimeInterval, to end: TimeInterval) -> [HeardWord] {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parts.isEmpty else { return [] }
        let step = (end - start) / Double(parts.count)
        return parts.enumerated().map { HeardWord(text: $1, time: start + step * Double($0)) }
    }

    private static func stream<S: AsyncSequence & Sendable, T>(_ s: S, _ map: @escaping @Sendable (S.Element) -> T) -> AsyncThrowingStream<T, Error> where S.Element: Sendable {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await element in s { continuation.yield(map(element)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
