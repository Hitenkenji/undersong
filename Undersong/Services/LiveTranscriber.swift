import AVFoundation
import Speech
import UndersongCore

/// On-device speech recognition of the singing, in the song's language.
///
/// Used two ways: as the "referee" that keeps published lyrics aligned with what is
/// actually sung, and as the lyrics source itself when no lyrics or captions exist.
/// Recognition requests are recycled every 50 s because iOS caps a request at about a minute.
final class LiveTranscriber {
    /// Rolling window of recently heard words, stamped on the session clock.
    private(set) var recentWords: [HeardWord] = []
    /// Finished phrases, for building lyrics when none exist ("from audio" lines).
    var onPhrase: (@Sendable (String, TimeInterval) -> Void)?

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var requestStartedAt: TimeInterval = 0
    private var lastCommittedSegment = 0
    /// When to start a new request after the last one ended or failed.
    private var retryAt: TimeInterval?
    private var failures = 0
    private let lock = NSLock()
    private(set) var language: SongLanguage?
    /// iOS 26's on-device recognizer (`OnDeviceSpeech`), once it's running; typed `Any`
    /// so this class still builds for iOS 18.
    private var onDevice: AnyObject?
    private var onDeviceFinal: [HeardWord] = []
    private var onDeviceVolatile: [HeardWord] = []
    private var generation = 0
    private var droppedEnglish = 0

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
        }
    }

    static func isSupported(_ language: SongLanguage) -> Bool {
        SFSpeechRecognizer(locale: Locale(identifier: language.speechLocaleIdentifier))?.isAvailable ?? false
    }

    func start(language: SongLanguage) {
        stop()
        self.language = language
        // Not allowed (or never asked, as in a simulated play, where even asking for the
        // status raises iOS's question): the words are heard online only.
        guard !SimulatedPlay.isOn, SFSpeechRecognizer.authorizationStatus() == .authorized else {
            print("[Undersong] speech on the phone: not allowed, hearing the words online only")
            return
        }
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: language.speechLocaleIdentifier))
        // iOS has no Urdu or Punjabi speech model. Sung Urdu and Hindi are the same spoken
        // language, so the Hindi model hears Urdu songs (and Punjabi ones well enough).
        if recognizer == nil, [.urdu, .punjabi].contains(language) {
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: SongLanguage.hindi.speechLocaleIdentifier))
        }
        print("[Undersong] speech for \(language.rawValue): \(recognizer.map { $0.locale.identifier } ?? "unavailable")")
        beginRequest()
        startOnDevice(language)
    }

    /// Moves to iOS 26's on-device recognizer when it knows the language (Hindi is tried
    /// for Urdu and Punjabi too). The older recognizer keeps listening until it's ready.
    private func startOnDevice(_ language: SongLanguage) {
        #if compiler(>=6.2)
        guard #available(iOS 26.0, *) else { return }
        generation += 1
        let mine = generation
        // Sung Urdu, Punjabi and Hindi are the same spoken language to a recognizer, and the
        // Hindi model is the strongest of them (the Urdu one hears English in film songs).
        let hindi = SongLanguage.hindi.speechLocaleIdentifier
        let identifiers = language.isHindustani
            ? [hindi] + (language == .hindi ? [] : [language.speechLocaleIdentifier])
            : [language.speechLocaleIdentifier]
        Task { [weak self] in
            for identifier in identifiers {
                let speech = OnDeviceSpeech()
                speech.onWords = { [weak self] words, final in self?.heardOnDevice(words, final: final) }
                guard await speech.start(localeIdentifier: identifier) else { continue }
                guard let self, self.generation == mine else { speech.stop(); return }
                // Hand over: stop the older recognizer.
                self.task?.cancel()
                self.request?.endAudio()
                self.task = nil
                self.request = nil
                self.lock.withLock { self.onDevice = speech }
                return
            }
        }
        #endif
    }

    private func heardOnDevice(_ words: [HeardWord], final: Bool) {
        // On music, a recognizer sometimes invents English sentences. In a Hindi or Urdu
        // song that's noise, not lyrics.
        if language?.isHindustani == true, ScreenTextInterpreter.looksEnglish(words.map(\.text).joined(separator: " ")) {
            droppedEnglish += 1
            if droppedEnglish <= 3 || droppedEnglish % 20 == 0 {
                print("[Undersong] ignored English-sounding speech (\(droppedEnglish)): \(words.prefix(8).map(\.text).joined(separator: " "))")
            }
            if final { lock.withLock { onDeviceVolatile = [] } }
            return
        }
        let all: [HeardWord] = lock.withLock {
            if final {
                onDeviceFinal.append(contentsOf: words)
                onDeviceVolatile = []
            } else {
                onDeviceVolatile = words
            }
            let cutoff = SessionClock.now - 30
            onDeviceFinal.removeAll { $0.time < cutoff }
            recentWords = onDeviceFinal + onDeviceVolatile
            return recentWords
        }
        if final, let first = words.first {
            onPhrase?(words.map(\.text).joined(separator: " "), first.time)
            print("[Undersong] heard: \(all.suffix(8).map(\.text).joined(separator: " "))")
        }
    }

    func stop() {
        generation += 1
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), let speech = lock.withLock({ onDevice }) as? OnDeviceSpeech { speech.stop() }
        #endif
        lock.withLock {
            onDevice = nil
            onDeviceFinal = []
            onDeviceVolatile = []
        }
        task?.cancel()
        request?.endAudio()
        task = nil
        request = nil
        lock.withLock { recentWords.removeAll() }
    }

    private var lastFormat: AVAudioFormat?

    func append(_ buffer: AVAudioPCMBuffer) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), let speech = lock.withLock({ onDevice }) as? OnDeviceSpeech {
            speech.append(buffer)
            return
        }
        #endif
        // The mic and the phone's own sound (screen reading) differ in format: a request
        // takes one format, so start a new one when it changes.
        if let lastFormat, lastFormat != buffer.format { beginRequest() }
        lastFormat = buffer.format
        request?.append(buffer)
        let now = SessionClock.now
        if let retryAt, now >= retryAt {
            self.retryAt = nil
            beginRequest()
        } else if now - requestStartedAt > 50 {
            beginRequest()
        }
    }

    /// Heard words from the last `seconds`.
    func window(seconds: TimeInterval = 10) -> [HeardWord] {
        let cutoff = SessionClock.now - seconds
        return lock.withLock { recentWords.filter { $0.time >= cutoff } }
    }

    private func beginRequest() {
        task?.finish()
        request?.endAudio()
        guard let recognizer, recognizer.isAvailable else {
            print("[Undersong] speech recognizer unavailable")
            requestStartedAt = SessionClock.now   // try again in 50 s
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if recognizer.supportsOnDeviceRecognition {
            // Keeps audio on the phone, as promised in onboarding.
            request.requiresOnDeviceRecognition = true
        }
        self.request = request
        requestStartedAt = SessionClock.now
        lastCommittedSegment = 0
        let startedAt = requestStartedAt

        if failures == 0 {
            print("[Undersong] speech request started (\(recognizer.locale.identifier), on-device \(request.requiresOnDeviceRecognition))")
        }
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let error {
                // Errors from a request we already replaced (209 after a cancel) are noise.
                guard startedAt == self.requestStartedAt else { return }
                // "No speech detected" and similar end the task: start a fresh one soon,
                // backing off (1, 2, 4… 30 s) so a failing recognizer doesn't spin.
                let code = (error as NSError).code
                self.failures += 1
                let wait = min(30, pow(2, Double(self.failures - 1)))
                if self.failures <= 3 || self.failures % 10 == 0 {
                    print("[Undersong] speech error \(code): \(error.localizedDescription) (retry in \(Int(wait)) s, failure \(self.failures))")
                }
                self.retryAt = SessionClock.now + wait
                return
            }
            guard let result else { return }
            self.failures = 0
            let segments = result.bestTranscription.segments
            // Partial results often carry no timestamps yet (0): stamp those words with when
            // they arrived, or they look as old as the request and fall out of the window.
            let arrived = SessionClock.now
            let previous = self.lock.withLock { self.recentWords.filter { $0.time >= startedAt } }
            let words = segments.enumerated().map { i, segment -> HeardWord in
                if segment.timestamp > 0 { return HeardWord(text: segment.substring, time: startedAt + segment.timestamp) }
                let earlier = i < previous.count && previous[i].text == segment.substring ? previous[i].time : arrived
                return HeardWord(text: segment.substring, time: earlier)
            }
            if words.count > previous.count, Int(arrived) % 10 == 0 {
                print("[Undersong] heard: \(words.suffix(8).map(\.text).joined(separator: " "))")
            }
            self.lock.withLock {
                self.recentWords.removeAll { $0.time >= startedAt }
                self.recentWords.append(contentsOf: words)
                let cutoff = SessionClock.now - 30
                self.recentWords.removeAll { $0.time < cutoff }
            }
            // Commit a phrase whenever the singer pauses for ~0.8 s.
            self.commitPhrases(segments, startedAt: startedAt, final: result.isFinal)
            if result.isFinal, startedAt == self.requestStartedAt { self.retryAt = SessionClock.now }
        }
    }

    private func commitPhrases(_ segments: [SFTranscriptionSegment], startedAt: TimeInterval, final: Bool) {
        guard lastCommittedSegment < segments.count else { return }
        var phraseStart = lastCommittedSegment
        for i in lastCommittedSegment..<segments.count {
            let isLast = i == segments.count - 1
            let gapAfter = isLast ? 0 : segments[i + 1].timestamp - (segments[i].timestamp + segments[i].duration)
            if gapAfter > 0.8 || (isLast && final) || i - phraseStart >= 9 {
                let text = segments[phraseStart...i].map(\.substring).joined(separator: " ")
                onPhrase?(text, startedAt + segments[phraseStart].timestamp)
                phraseStart = i + 1
                lastCommittedSegment = i + 1
            }
        }
    }
}

/// Monotonic clock shared by every part of a listening session.
enum SessionClock {
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
