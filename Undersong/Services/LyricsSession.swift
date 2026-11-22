import Foundation
import Observation
import SwiftData
import UndersongCore

/// Runs one listening session end to end, following the pipeline in the product plan:
///
/// 1. Identify the song: Apple Music's now-playing info if available, else ShazamKit.
/// 2. Get lyrics: the user's saved/pasted lyrics, then LRCLIB (opt-in, fetched on device).
/// 3. Check against the audio: on-device speech keeps the lyrics aligned, notices cut
///    verses and jumps, and spots versions that don't match at all.
/// 4. Fallback: transcribe the audio itself and translate that ("from audio" badge).
@MainActor
@Observable
final class LyricsSession {
    enum Phase: Equatable {
        case idle
        case listening          // mic on, waiting for a match
        case loadingLyrics
        case following          // lyrics on screen and in sync
        case transcribing       // no lyrics: building them from audio
        case limitReached
        case failed(String)
    }

    // MARK: Published state
    private(set) var phase: Phase = .idle
    private(set) var song: SongIdentity?
    private(set) var artworkURL: URL?
    private(set) var lyrics: Lyrics?
    private(set) var position: LyricsTracker.Position?
    private(set) var level: Float = 0
    private(set) var isTranslating = false
    private(set) var translationError: String?
    /// One-line status such as "Skipped ahead: this looks like a shorter edit".
    private(set) var syncNote: String?
    var showPaywall = false
    private(set) var paywallReason: PaywallView.Reason = .upgrade

    var isActive: Bool { phase != .idle && phase != .limitReached && !isFailed }
    private var isFailed: Bool { if case .failed = phase { true } else { false } }

    var currentLine: LyricLine? { position.flatMap { p in lyrics?.lines[safe: p.lineIndex] } }
    var nextLine: LyricLine? { position.flatMap { p in lyrics?.lines[safe: p.lineIndex + 1] } }
    var script: Script { lyrics?.script ?? .latin }

    // MARK: Dependencies
    private let settings: UserSettings
    private let subscriptions: SubscriptionStore
    private let usage: UsageStore
    private let translator: TranslationCoordinator
    private let pip: LyricsPiPController
    private let liveActivity = LiveActivityManager()
    private var modelContext: ModelContext?

    private let audio = AudioListener()
    private let recognizer = SongRecognizer()
    private let transcriber = LiveTranscriber()
    private let lrclib = LRCLIBClient()

    private var tracker: LyricsTracker?
    private var loop: Task<Void, Never>?
    private var lastIngest: TimeInterval = 0
    private var shownSince: TimeInterval?
    private var pendingCountKey: String?
    private var quietSince: TimeInterval?
    private var lastLineIndex: Int?
    private var songLanguage: SongLanguage?
    private var listeningSince: TimeInterval = 0

    init(settings: UserSettings, subscriptions: SubscriptionStore, usage: UsageStore,
         translator: TranslationCoordinator, pip: LyricsPiPController) {
        self.settings = settings
        self.subscriptions = subscriptions
        self.usage = usage
        self.translator = translator
        self.pip = pip
        wireAudio()
    }

    func attach(modelContext: ModelContext) { self.modelContext = modelContext }

    // MARK: - Control

    func start() async {
        guard !isActive else { return }
        reset()
        guard await AudioListener.requestPermission() else {
            phase = .failed("Undersong needs the microphone to hear the music. You can turn it on in Settings › Undersong.")
            return
        }
        _ = await LiveTranscriber.requestPermission()

        songLanguage = settings.listeningLanguages.first
        // Right after the permission alerts the app may not be fully active yet, and a
        // call or another recorder can briefly hold the mic ('!pri'), so retry a few times.
        var startError: Error?
        for attempt in 0..<4 {
            do {
                try audio.start()
                startError = nil
                break
            } catch {
                startError = error
                try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
            }
        }
        if let startError {
            phase = .failed(startError.localizedDescription)
            return
        }
        if let language = songLanguage { transcriber.start(language: language) }
        phase = .listening
        startLoop()

        // Apple Music knows the exact song and position, even with headphones.
        if let now = NowPlayingService.appleMusic(), now.isPlaying {
            await identified(now.identity, songTime: now.position, speed: 1, artwork: nil)
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        audio.stop()
        transcriber.stop()
        liveActivity.end()
        pip.stop()
        phase = .idle
    }

    /// Shows lyrics the user pasted or imported, then lines them up with the audio.
    func usePastedLyrics(_ text: String, title: String, artist: String) async {
        let identity = SongIdentity(title: title.isEmpty ? "Pasted lyrics" : title, artist: artist)
        let parsed = text.contains("[0") ? LRCParser.parse(text, source: .user) : LRCParser.plain(text, source: .user)
        if !isActive { await start() }
        song = identity
        await gate(identity) { [weak self] in await self?.present(parsed, for: identity) }
    }

    /// Opens a song from the library (always free) and listens to keep it in sync.
    func open(_ saved: SavedSong) async {
        guard let lyrics = saved.lyrics else { return }
        if !isActive { await start() }
        let identity = SongIdentity(title: saved.title, artist: saved.artist)
        song = identity
        await present(lyrics, for: identity, alreadyTranslated: saved.targetLanguageCode == settings.targetLanguage.rawValue)
    }

    // MARK: - Pipeline

    private func wireAudio() {
        audio.addConsumer { [recognizer, transcriber] buffer, time in
            recognizer.append(buffer, at: time)
            transcriber.append(buffer)
        }
        audio.onLevel = { [weak self] level in
            Task { @MainActor in self?.level = level }
        }
        recognizer.onMatch = { [weak self] match in
            Task { @MainActor in
                await self?.identified(match.identity, songTime: match.songTime, speed: match.speed, artwork: match.artworkURL)
            }
        }
        transcriber.onPhrase = { [weak self] text, time in
            Task { @MainActor in self?.heardPhrase(text, at: time) }
        }
    }

    private func identified(_ identity: SongIdentity, songTime: TimeInterval, speed: Double, artwork: URL?) async {
        // Shazam keeps matching while we listen; a new song means the track changed.
        if let song, song.stableKey == identity.stableKey {
            tracker?.seed(songTime: songTime, atClock: SessionClock.now)
            return
        }
        song = identity
        artworkURL = artwork
        if abs(speed - 1) > 0.05 { syncNote = speed > 1 ? "Sped-up version detected" : "Slowed version detected" }

        await gate(identity) { [weak self] in
            guard let self else { return }
            self.phase = .loadingLyrics
            if let saved = self.savedSong(for: identity), let lyrics = saved.lyrics {
                await self.present(lyrics, for: identity, alreadyTranslated: saved.targetLanguageCode == self.settings.targetLanguage.rawValue)
            } else if self.settings.useCommunityLyrics, let lyrics = try? await self.lrclib.lyrics(for: identity) {
                await self.present(lyrics, for: identity)
            } else {
                self.beginTranscribing()
            }
            self.tracker?.seed(songTime: songTime, atClock: SessionClock.now)
        }
    }

    /// Applies the free-tier rule before showing anything.
    private func gate(_ identity: SongIdentity, then show: @escaping () async -> Void) async {
        let decision = usage.decide(songKey: identity.stableKey,
                                    entitlement: subscriptions.entitlement,
                                    history: historyKeys())
        switch decision {
        case .allowed(let willCount):
            pendingCountKey = willCount ? identity.stableKey : nil
            await show()
        case .replay:
            pendingCountKey = nil
            await show()
        case .limitReached:
            paywallReason = .dailyLimit
            showPaywall = true
            stop()
            phase = .limitReached
        case .fairUseCap:
            stop()
            phase = .failed("You've translated 50 new songs today. Your library still works, and new songs unlock at midnight.")
        }
    }

    private func present(_ lyrics: Lyrics, for identity: SongIdentity, alreadyTranslated: Bool = false) async {
        var lyrics = lyrics
        let language = lyrics.language ?? Self.language(for: lyrics.script, preferring: settings.listeningLanguages)
        lyrics.language = language
        if language != transcriber.language { transcriber.start(language: language) }
        songLanguage = language

        for i in lyrics.lines.indices where lyrics.lines[i].transliteration == nil {
            let r = Transliterator.romanize(lyrics.lines[i].text, language: language, style: settings.romanizationStyle)
            lyrics.lines[i].transliteration = r.text
        }
        self.lyrics = lyrics
        tracker = LyricsTracker(lyrics: lyrics)
        phase = .following
        shownSince = SessionClock.now
        if settings.liveActivityEnabled { liveActivity.start(song: identity) }
        save(lyrics, for: identity)
        if !alreadyTranslated { await translateAll() }
    }

    private func beginTranscribing() {
        lyrics = Lyrics(lines: [], language: songLanguage, source: .audio)
        tracker = nil
        phase = .transcribing
        shownSince = SessionClock.now
        if let song, settings.liveActivityEnabled { liveActivity.start(song: song) }
    }

    /// In transcription mode each finished phrase becomes a line ("from audio").
    private func heardPhrase(_ text: String, at time: TimeInterval) {
        switch phase {
        case .transcribing:
            appendHeardLine(text)
        case .listening where song == nil && SessionClock.now - listeningSince > 20:
            // No match after ~20 s: treat it as an unknown song and translate what we hear.
            let stamp = Date.now.formatted(date: .abbreviated, time: .shortened)
            let identity = SongIdentity(title: "Song heard \(stamp)", artist: "Unknown artist")
            song = identity
            Task {
                await gate(identity) { [weak self] in
                    self?.beginTranscribing()
                    self?.appendHeardLine(text)
                }
            }
        default:
            break
        }
    }

    private func appendHeardLine(_ text: String) {
        guard var lyrics else { return }
        let language = songLanguage ?? .english
        var line = LyricLine(id: lyrics.lines.count, start: nil, text: text, source: .audio)
        line.transliteration = Transliterator.romanize(text, language: language, style: settings.romanizationStyle).text
        lyrics.lines.append(line)
        self.lyrics = lyrics
        position = .init(lineIndex: line.id, lineProgress: 1, wordIndex: line.words.count - 1)
        Task { await translate(lines: [line.id]) }
    }

    private func translateAll() async {
        guard let lyrics else { return }
        await translate(lines: Array(lyrics.lines.indices))
    }

    private func translate(lines indices: [Int]) async {
        guard let lyrics, let song, !indices.isEmpty else { return }
        let target = settings.targetLanguage
        if lyrics.language == target { return }
        isTranslating = true
        defer { isTranslating = false }
        let request = TranslationRequest(song: song, source: lyrics.language, target: target,
                                         lines: indices.map { lyrics.lines[$0].text })
        do {
            let translated = try await translator.translate(request)
            guard var current = self.lyrics else { return }
            for t in translated where t.index < indices.count {
                let i = indices[t.index]
                guard current.lines.indices.contains(i) else { continue }
                current.lines[i].translation = t.meaning
                // Prefer the model's transliteration where our rules were guessing.
                if let tr = t.transliteration,
                   Transliterator.romanize(current.lines[i].text, language: current.language, style: settings.romanizationStyle).certainty < 0.8 {
                    current.lines[i].transliteration = tr
                }
            }
            self.lyrics = current
            tracker?.updateAnnotations(from: current)
            translationError = nil
            save(current, for: song)
        } catch {
            translationError = error.localizedDescription
        }
    }

    // MARK: - Loop

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func tick() {
        let now = SessionClock.now

        // Every 3 s, check the lyrics against what is actually being sung.
        if var tracker, now - lastIngest > 3 {
            lastIngest = now
            let status = tracker.ingest(transcriber.window(seconds: 10))
            switch status {
            case .jumped(let by):
                syncNote = by > 0 ? "Skipped ahead: this looks like a shorter edit" : "Jumped back: a repeated part"
            case .mismatch:
                syncNote = "These lyrics don't match this version, so Undersong is translating what it hears"
                self.tracker = nil
                beginTranscribing()
                return
            default: break
            }
            self.tracker = tracker
        }

        if let tracker {
            let lead = settings.slowMode ? 1.5 : 0
            position = tracker.position(atClock: now + lead)
        }

        if let line = currentLine, position?.lineIndex != lastLineIndex {
            lastLineIndex = position?.lineIndex
            liveActivity.update(line: line, script: script, listening: true)
            SharedStore.defaults.set(line.text, forKey: SharedStore.Key.lastLine)
            SharedStore.defaults.set(line.translation, forKey: SharedStore.Key.lastTranslation)
        }
        pip.render(session: self, settings: settings)

        // A song counts toward the free tier only after 30 s on screen.
        if let key = pendingCountKey, let since = shownSince, usage.policy.shouldCount(shownFor: now - since) {
            usage.record(songKey: key)
            pendingCountKey = nil
        }

        // Never keep listening when nothing is playing.
        if level < 0.02 {
            if quietSince == nil { quietSince = now }
            if let q = quietSince, now - q > 30 {
                syncNote = "Stopped listening: no music for 30 seconds"
                stop()
            }
        } else {
            quietSince = nil
        }
    }

    // MARK: - Helpers

    private func reset() {
        song = nil
        artworkURL = nil
        lyrics = nil
        position = nil
        tracker = nil
        syncNote = nil
        translationError = nil
        shownSince = nil
        pendingCountKey = nil
        quietSince = nil
        lastLineIndex = nil
        lastIngest = SessionClock.now
        listeningSince = SessionClock.now
    }

    private func historyKeys() -> Set<String> {
        guard let modelContext else { return [] }
        let all = (try? modelContext.fetch(FetchDescriptor<SavedSong>())) ?? []
        return Set(all.map(\.key))
    }

    private func savedSong(for identity: SongIdentity) -> SavedSong? {
        guard let modelContext else { return nil }
        let key = identity.stableKey
        return try? modelContext.fetch(FetchDescriptor<SavedSong>(predicate: #Predicate { $0.key == key })).first
    }

    private func save(_ lyrics: Lyrics, for identity: SongIdentity) {
        guard let modelContext, !identity.title.isEmpty else { return }
        if let existing = savedSong(for: identity) {
            existing.lyrics = lyrics
            existing.lastPlayed = .now
            existing.targetLanguageCode = settings.targetLanguage.rawValue
        } else {
            modelContext.insert(SavedSong(identity: identity, lyrics: lyrics, target: settings.targetLanguage))
        }
        try? modelContext.save()
        SharedStore.defaults.set(identity.title, forKey: SharedStore.Key.lastSongTitle)
        SharedStore.defaults.set(identity.artist, forKey: SharedStore.Key.lastSongArtist)
    }

    static func language(for script: Script, preferring preferred: [SongLanguage]) -> SongLanguage {
        if let match = preferred.first(where: { $0.script == script }) { return match }
        switch script {
        case .nastaliq: return .urdu
        case .persian: return .persian
        case .arabic: return .arabic
        case .devanagari: return .hindi
        case .gurmukhi: return .punjabi
        case .hangul: return .korean
        case .latin: return .spanish
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
