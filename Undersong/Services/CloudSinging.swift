import AVFoundation
import UndersongCore

/// "Recognise singing online": sends short clips of the music to Undersong's backend,
/// where Whisper writes down the sung words (`POST /v1/transcribe`). Apple's speech
/// recognition is made for talking and can't follow singing over music; Whisper can,
/// and the words then name the song (a mashup's parts, or songs Shazam doesn't know).
///
/// Off unless the listener turns it on in Settings. Clips are sent only while Undersong
/// is trying to name a song, and the backend doesn't keep them.
final class CloudSinging: @unchecked Sendable {
    /// Heard words, stamped on the session clock across the clip they came from.
    var onWords: (@Sendable ([HeardWord]) -> Void)?
    /// Set by the session: true while a song needs naming and the listener allowed it.
    var isWanted = false
    var language: String?
    /// The current song's words (when it's known but not yet placed, or a remix): Whisper
    /// hears faint singing through a heavy beat far better when it knows the vocabulary.
    var prompt: String?
    /// The song (or video title) this is from, and the line heard just before: they help
    /// the online listener make out the words.
    var songTitle: String?
    var before: String?
    /// How long the sound took to reach us (mic or the phone's own sound), set by the session.
    var latency: TimeInterval = 0
    /// Captions: every so often the same clip goes once more with no language given, so
    /// Whisper says which language is spoken (a video can be in any of them). Its words
    /// aren't used: the clip in the expected language is the one shown.
    var probesLanguage = false
    /// The language Whisper heard (its code, "ur"), and how sure it was when it says.
    /// With the clip's words, as heard in that language.
    var onLanguage: (@Sendable (String, Double?, String) -> Void)?
    /// UnderSong: what a clip was heard as when Whisper was told it's Arabic (for a
    /// recitation: not a sign the words are Arabic, see `probeLanguage`).
    /// With when the clip's sound began and ended, on the session clock.
    var onArabicProbe: (@Sendable (String, TimeInterval, TimeInterval) -> Void)?
    /// Whether a clip that reads like the Quran is heard again as Arabic (captions). Songs
    /// aren't: an Urdu song's Quranic words don't make it a recitation.
    var rehearsQuran = true
    private var lastProbe: TimeInterval = -1000
    /// Whether a clip that reads like the prompt's word list is dropped (see `repeatsPrompt`).
    var checksPromptEcho = true
    /// Captions: whether text heard in another language may be a recitation (words of the
    /// Quran written in Urdu letters, or half lost). Such a clip is heard again as Arabic.
    /// Given whether a recitation was heard lately (`recitationNearby`).
    var looksQuranic: (@Sendable (String, Bool) -> Bool)?
    /// Set by the session: a recitation's opening or ayahs were heard lately, so a clip with
    /// fewer of the Quran's words may be its next ayah.
    var recitationNearby = false
    /// Set by the session: a recitation may be starting (its opening, or the Quran's words,
    /// heard in the last 20 s), and isn't placed yet. Talk clips are then cut as the first
    /// ones are, at 2 to 4.5 s: a reciter draws words out without pausing, and al-Mulk's
    /// first ayah went in one 9.8 s clip, placed 12 s after it began.
    var recitationLikely = false
    /// The opening (the ta'awwudh or basmala) just heard, no surah found yet: the first ayah's
    /// clip is cut sooner still (see `recitationPhrases`). Not after an ayah quoted in a talk,
    /// whose words after it are heard better in longer clips.
    var recitationStarting = false
    /// Set by the session while it follows a recitation with a translation read after each
    /// ayah: heard in the translation's language, a clip with the next ayah in it can drop
    /// the ayah ("ونيسرك لليسرى" went unheard inside a clip of Urdu), so each clip with
    /// words in it is heard as Arabic too.
    var expectsAyah = false
    /// Whether the clip heard again as Arabic is recited all through: then it's the one
    /// shown. Otherwise (an ayah and a translation of it in one clip) the clip as first heard
    /// is shown, and the Arabic goes to `onArabic`, only to find the ayah in it.
    var isRecitation: (@Sendable (String) -> Bool)?
    var onArabic: (@Sendable ([HeardWord]) -> Void)?
    static let probeEvery: TimeInterval = 15
    /// UnderSong, no song named: the Quran's words came back from a clip heard as Arabic
    /// lately, so each clip is heard as Arabic too (not only the first three and one every
    /// 15 s): a recitation picked up mid-surah is found from the clips after those.
    var probesEachClip = false
    /// Seconds of sound kept while clips aren't wanted yet (set by the session as listening
    /// starts): the first clip then holds the first words, and goes as soon as it's long
    /// enough. Clips start 1.5 s into listening, after recognition's first try, and
    /// al-Fatiha's first clip went 6.2 s in, holding only 2.2 to 6.2 s of the basmala.
    var prerollSeconds: TimeInterval = 0

    static let sampleRate = 16_000.0
    /// Seconds of sound per clip, set by the session.
    var clipSeconds = 8.0
    /// Captions: nothing said is lost. While a reply is slow or a clip failed, up to
    /// `longestClip` of sound is held and goes in the next clip, and a failed one is tried
    /// again within seconds (not after a minute, with what was said meanwhile dropped).
    var keepsEverything = false
    /// The server takes up to 600 KB of WAV, about 18.7 s.
    static let longestClip = 18.0
    /// Captions: a clip ends where the speaker (or reciter, see `followsRecitation`) pauses,
    /// so it holds whole phrases. Whisper hears a sentence cut at a fixed 5 s about twice as
    /// badly as the whole of it. Set by the session.
    var cutsAtPauses = false
    /// Talk clips after the first: seconds of the sound before each clip sent with it, so
    /// the words at a cut are heard in context (the server leaves out what's said in them).
    /// Off until measured to help; test builds take it from UNDERSONG_TALK_CONTEXT.
    var contextSeconds: TimeInterval = CloudSinging.defaultContext
    static var defaultContext: TimeInterval {
        #if DEBUG
        if let given = ProcessInfo.processInfo.environment["UNDERSONG_TALK_CONTEXT"].flatMap(Double.init), given >= 0, given <= 5 {
            return given
        }
        #endif
        return 0
    }
    static let phrase = PhraseCuts.current
    /// The first two clips of talk, and the first two after a silence: cut sooner, so the
    /// first words (or the ayah a recitation starts at) show sooner. (Cut sooner still, at
    /// 1.5 to 3 s, the first line came no sooner, and Spanish was heard worse: 0.083 WER
    /// against 0.052, a short clip's words garbled or split.)
    static let firstPhrases = PhraseCuts.given(in: "UNDERSONG_FIRST_PHRASE_CUTS")
        ?? PhraseCuts(shortest: 2, longPauseUntil: 3.5, longest: 4.5, longPause: 0.4, shortPause: 0.25)
    /// A silence this long before talk starts the first phrases over (test builds take it
    /// from UNDERSONG_RESTART_AFTER). After 1.5 s, read Urdu sentences with a gap between
    /// each were cut into two or three short clips apiece, and words were split at the cuts:
    /// 0.214 WER. After 5 s, 0.150, with the first line as soon and lines 0.4 s later.
    static let restartAfter: TimeInterval = {
        #if DEBUG
        if let given = ProcessInfo.processInfo.environment["UNDERSONG_RESTART_AFTER"].flatMap(Double.init), given >= 0.5 { return given }
        #endif
        return 5
    }()
    /// Test builds, UNDERSONG_RECITATION_ENGINE=scribe: a recitation being followed in
    /// captions, and clips heard again as Arabic, go to the engine best at talk (Scribe) as
    /// well, to measure against Whisper on the same recitations.
    static let recitationByScribe: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["UNDERSONG_RECITATION_ENGINE"] == "scribe"
        #else
        return false
        #endif
    }()
    /// Test builds only, UNDERSONG_RESUME_AFTER: after a shorter silence than `restartAfter`,
    /// the clip after it is cut sooner, at 3 to 6 s (cuts from UNDERSONG_RESUME_PHRASE_CUTS).
    /// Off: after 1.5 s it made Urdu's read sentences 0.016 worse (29 clips against 25, less
    /// to hear each by), and the Turkish that came back 14.4 s after a "2 s" pause was a
    /// quiet clip heard as nothing, with the next sentence's own quiet start after it.
    static let resumePhrases = PhraseCuts.given(in: "UNDERSONG_RESUME_PHRASE_CUTS")
        ?? PhraseCuts(shortest: 3, longPauseUntil: 5, longest: 6, longPause: 0.4, shortPause: 0.25)
    static let resumeAfter: TimeInterval? = {
        #if DEBUG
        if let given = ProcessInfo.processInfo.environment["UNDERSONG_RESUME_AFTER"].flatMap(Double.init), given >= 0.5, given < 30 { return given }
        #endif
        return nil
    }()
    /// A recitation likely starting (the opening heard, no surah found yet): its first ayah
    /// has no pause in it to cut at, and waiting for 4.5 s of it before sending (al-Mulk's
    /// first words were sent 4.8 s into the ayah) left the surah found 8.5 s after it began.
    /// Four of Alafasy's words take about 3.5 s.
    static let recitationPhrases = PhraseCuts(shortest: 2, longPauseUntil: 3, longest: 3.5, longPause: 0.35, shortPause: 0.25)
    /// Set by the session: a recitation being followed in captions (not as the next surah
    /// may begin, see `recitationStarting`). Its clips end where the reciter pauses, at 2.5
    /// to 5 s (`followingPhrases`): an ayah's last words go as soon as the pause after them
    /// begins. Steady 5 s clips cut them off from it: Sudais's "ألم يأتكم نذير", said before
    /// his pause at al-Mulk 8's end, went in a clip sent 1.8 s into the 9th, and the card
    /// waited for it, 2.6 s late. They go to the engine they went to before, not as talk.
    var followsRecitation = false
    static let followingPhrases = PhraseCuts(shortest: 2.5, longPauseUntil: 4, longest: 5, longPause: 0.35, shortPause: 0.25)
    /// Captions: a voice across the table is quiet on the mic. A clip whose loudest moments
    /// are a voice is sent, though the whole of it is quiet (see `voiceLevel`).
    var hearsQuietSpeech = false
    /// Captions with the language still unknown: Whisper names the language of each clip.
    /// Given that language's code, the one to hear the clip in instead, when it's written
    /// differently for the listener (Urdu heard as Hindi is written in Devanagari): the clip
    /// is then heard again in that one.
    var hearsAs: [String: String] = [:]
    private let lock = NSLock()
    private var samples: [Int16] = []
    private var samplesEndClock: TimeInterval = 0
    /// Samples heard since the last clip was cut.
    private var unsent = 0
    private var lastSent: TimeInterval = 0
    /// Clips sent and not answered yet. Captions send the next clip while earlier ones are
    /// still out (a slow reply mustn't hold up what's said meanwhile), and pass their words
    /// on in the order they were said (see `answer`).
    private var inFlight = 0
    /// UnderSong while it names what's playing: a second clip goes while a reply is slow.
    /// (One took 9.6 s, the next clip waited for it, and 1.9 s of al-Fatiha's second ayah,
    /// past what's held meanwhile, was never sent: the surah was found at 27 s, not 18.)
    private var maxInFlight: Int { keepsEverything ? 4 : probesLanguage ? 2 : 1 }
    private var sentCount = 0
    private var passedOn = 0
    /// The first clip sent since listening last restarted (see `letGoClipsInFlight`).
    private var firstOfRun = 1
    private var answered: [Int: (at: TimeInterval, pass: () -> Void)] = [:]
    /// How long a reply waits for a slower one sent before it: then that one is let go.
    static let orderWait: TimeInterval = 12
    /// Clips cut since listening began, and the length of the first two in captions.
    private var clipsThisRun = 0
    static let firstClip: TimeInterval = 3

    /// Captions: opens the connection and wakes the server's listener with half a second
    /// of silence before the first clip, so the first words don't wait on that (the first
    /// replies took twice as long as the rest).
    func warmUp() {
        Self.wake()
    }

    /// When the server's listener was last woken (see `prewarm`).
    nonisolated(unsafe) private static var lastWokenAt: TimeInterval = -1000
    private static let wakeLock = NSLock()

    /// Wakes the server's listener when the app opens or comes back, before Start is tapped:
    /// a cold start held a recitation's first reply 5.5 s (the others took 2 to 4 s), and
    /// the surah was found 10.8 s in. At most once a minute.
    static func prewarm() {
        let now = SessionClock.now
        let due = wakeLock.withLock { () -> Bool in
            guard now - lastWokenAt > 60 else { return false }
            lastWokenAt = now
            return true
        }
        if due { wake() }
    }

    private static func wake() {
        wakeLock.withLock { lastWokenAt = SessionClock.now }
        guard let base = CloudConfig.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("v1/transcribe"), resolvingAgainstBaseURL: false) else { return }
        components.queryItems = [URLQueryItem(name: "engine", value: "whisper")]
        guard let url = components.url else { return }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        request.httpBody = Self.wav([Int16](repeating: 0, count: Int(Self.sampleRate) / 2))
        Task {
            let started = SessionClock.now
            do {
                _ = try await URLSession.shared.data(for: request)
                print("[Undersong] singing online: warmed up in \(String(format: "%.1f", SessionClock.now - started)) s")
            } catch {
                let e = error as NSError
                print("[Undersong] singing online: warming up failed after \(String(format: "%.1f", SessionClock.now - started)) s: \(e.domain) \(e.code)")
            }
        }
    }
    private var converter: AVAudioConverter?
    private var failures = 0
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: CloudSinging.sampleRate, channels: 1, interleaved: true)!
    /// The mic and the phone's own sound arrive on different threads.
    private let appendLock = NSLock()

    func append(_ buffer: AVAudioPCMBuffer) {
        appendLock.lock()
        defer { appendLock.unlock() }
        let wanted = isWanted
        if !wanted, prerollSeconds <= 0 {
            lock.withLock {
                samples.removeAll(keepingCapacity: true)
                unsent = 0
                clipsThisRun = 0
                heldOver = nil
                lastBreak = SessionClock.now
            }
        }
        // The voice is noted while no clips are wanted too: the seconds before clips start
        // after a switch to following a recitation are the reciter's, not a pause.
        if converter == nil || converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: target) }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.int16ChannelData else { return }
        let now = SessionClock.now
        noteVoice(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)), at: now)
        guard wanted else {
            // Kept for the first clip, nothing sent yet (see `prerollSeconds`).
            let preroll = Int(prerollSeconds * Self.sampleRate)
            guard preroll > 0 else { return }
            lock.withLock {
                if now - samplesEndClock > 2 { samples.removeAll(keepingCapacity: true) }
                samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
                if samples.count > preroll { samples.removeFirst(samples.count - preroll) }
                samplesEndClock = now
                unsent = samples.count
                clipsThisRun = 0
                heldOver = nil
                lastBreak = now
            }
            return
        }
        let clip: (samples: [Int16], held: Int, leadIn: Int, carried: Bool)? = lock.withLock {
            // No sound came for a while (the phone's sound stops arriving when nothing plays):
            // what's held is from before that, and mustn't be sent with what's said next.
            if now - samplesEndClock > 2, !samples.isEmpty {
                samples.removeAll(keepingCapacity: true)
                unsent = 0
                // Talk after a silence starts afresh: its first phrases go sooner.
                if cutsAtPauses { clipsThisRun = 0 }
                heldOver = nil
                lastBreak = now
            }
            samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
            unsent += Int(out.frameLength)
            // Captions: the first words on screen sooner, from two shorter clips first. Music
            // not named yet: the first two at 4 s, so a recitation is known sooner (Ayat
            // al-Kursi's first clip went 9.3 s in, and the surah was found at 24 s). Not a
            // song's spot checks, whose longer clips keep its timing.
            let seconds = clipsThisRun < 2 && (keepsEverything || probesLanguage) ? min(clipSeconds, keepsEverything ? Self.firstClip : 4) : clipSeconds
            let keep = Int(seconds * Self.sampleRate)
            let hold = keepsEverything ? max(keep, Int(Self.longestClip * Self.sampleRate)) : keep * 2
            if samples.count > hold { samples.removeFirst(samples.count - hold) }
            samplesEndClock = now
            // Talk: a clip from the last cut to where the speaker pauses (see `PhraseCuts`), the
            // first two sooner, so the first words come quickly without being cut mid-phrase.
            if cutsAtPauses, keepsEverything, failures == 0 {
                let rate = Self.sampleRate
                var rule = recitationStarting ? Self.recitationPhrases : followsRecitation ? Self.followingPhrases
                    : clipsThisRun < 2 || recitationLikely ? Self.firstPhrases : Self.phrase
                guard inFlight < maxInFlight, unsent >= Int(rule.shortest * rate) else { return nil }
                let take = min(samples.count, unsent)
                // Speech after a silence (a video's pause, the room between turns): the silence
                // before the first word goes with it, but isn't counted as phrase, so the first
                // words go as soon as they make one. (None of it is let go: a soft first word
                // can look like hush, and 2 to 3 s of speech after each pause were lost that
                // way.) Five seconds of it or more: talk after a pause starts afresh, its first
                // two phrases sooner.
                let silence = Int(Self.hushAtStart(of: samples, span: take) * rate)
                var ruleName = recitationStarting ? "recitation" : followsRecitation ? "following" : clipsThisRun < 2 || recitationLikely ? "first" : "phrase"
                if silence >= Int(Self.restartAfter * rate), clipsThisRun > 0 {
                    clipsThisRun = 0
                    if !recitationStarting, !followsRecitation { rule = Self.firstPhrases; ruleName = "first" }
                } else if let after = Self.resumeAfter, silence >= Int(after * rate), Self.resumePhrases.longest < rule.longest {
                    rule = Self.resumePhrases
                    ruleName = "resume"
                }
                let spoken = take - silence
                let full = take >= Int(Self.phrase.longest * rate)
                guard spoken >= Int(rule.shortest * rate) || full else { return nil }
                var cut: Int
                var paused: TimeInterval = 0
                let forced = full || spoken >= Int(rule.longest * rate)
                if forced {
                    cut = Self.quietestPoint(in: samples, from: samples.count - max(min(take, spoken), Int(rule.shortest * rate)) * 45 / 100)
                } else {
                    guard let pause = Self.pauseAtEnd(of: samples, span: take),
                          pause >= (spoken < Int(rule.longPauseUntil * rate) ? rule.longPause : rule.shortPause) else { return nil }
                    paused = pause
                    // Into the pause by up to 0.2 s: the clip ends on the hush after the last
                    // word, and the next one starts with the rest of it.
                    let quiet = Int(pause * rate)
                    cut = samples.count - quiet + min(quiet / 2, Int(0.2 * rate))
                }
                cut = max(samples.count - take + 1, min(samples.count, cut))
                if !forced {
                    pauseCuts.append((now - Double(samples.count - cut) / rate - latency, paused))
                    pauseCuts.removeAll { $0.at < now - 60 }
                }
                #if DEBUG
                // Ending this long before the newest sound (what's after the cut waits for the next clip).
                print(String(format: "[Undersong] talk: clip of %.1f s cut %@ (%.1f s of silence before the first word, %@ rule), ending %.1f s before now",
                             Double(cut - (samples.count - take)) / rate, forced ? "at its longest" : "at a pause",
                             Double(silence) / rate, ruleName,
                             Double(samples.count - cut) / rate))
                #endif
                inFlight += 1
                clipsThisRun += 1
                lastSent = now
                unsent = samples.count - cut
                // The clip before this one heard as made up, with a voice in it: that voice goes
                // again in front of this one (see `holdOver`), if this one follows it: nothing
                // sent or let go as too quiet since, and no long pause before this one's first
                // word (held from before a two-minute silence, it was sent after it).
                var front: [Int16] = []
                if let over = heldOver {
                    heldOver = nil
                    if over.seq == sentCount, over.sentAt > lastBreak, now - over.sentAt < 15, silence < Int(3 * rate) {
                        front = over.samples
                    }
                }
                // The end of what came before, heard again for context (see `contextSeconds`);
                // not across a silence.
                let leadIn = front.isEmpty && clipsThisRun > 1 && silence < Int(rate) ? min(Int(contextSeconds * rate), samples.count - take) : 0
                // Sent from just before the first word: Whisper answered a clip that began with
                // a second or two of silence, then soft words, with a subtitler's credit
                // ("Altyazı M.K."). Only what's sent: the silence was counted as heard already.
                // With a voice carried in front, too: it then ends 0.4 s before the first word.
                var first = samples.count - take - leadIn
                if leadIn == 0, silence >= Int(0.8 * rate) {
                    first = min(cut - 1, first + silence - Int(0.4 * rate))
                }
                return (front + Array(samples[first..<cut]), samples.count - cut, leadIn, !front.isEmpty)
            }
            let wait = failures > 0 ? min(keepsEverything ? 6 : 60, 8 * pow(2, Double(failures))) : seconds
            guard inFlight < maxInFlight, now - lastSent >= wait, samples.count >= keep else { return nil }
            inFlight += 1
            clipsThisRun += 1
            lastSent = now
            if failures > 0, !keepsEverything {
                unsent = 0
                return (Array(samples.suffix(keep)), 0, 0, false)
            }
            // Everything since the last clip, when the last one took a while to come back:
            // otherwise the words said meanwhile are never heard (up to two clips' worth).
            let take = min(samples.count, max(keep, unsent))
            // Cut at the quietest moment of its last 45%, so a word (or an ayah and the
            // translation read after it) isn't split between two clips: what follows the cut
            // starts the next one. Quick speech can go a second and more without a pause.
            let cut = Self.quietestPoint(in: samples, from: samples.count - take * 45 / 100)
            unsent = samples.count - cut
            return (Array(samples[(samples.count - take)..<cut]), samples.count - cut, 0, false)
        }
        if let clip { send(clip.samples, endingAt: now - Double(clip.held) / Self.sampleRate, leadIn: clip.leadIn, carried: clip.carried) }
    }

    /// The level of each piece of sound over the last few seconds, and the seconds of it
    /// that were a voice, noted as they add up (see `voicedSeconds`).
    private var recentLevels: [Double] = []
    private var voicedTotal: TimeInterval = 0
    private var voicedMarks: [(at: TimeInterval, total: TimeInterval)] = []

    /// Whether this piece of sound is a voice, judged against the last few seconds' loudest
    /// and quietest (as `momentsAndQuiet` does): the pauses between a reciter's ayahs, and
    /// the end of the sound, don't add to `voicedTotal`.
    private func noteVoice(_ piece: UnsafeBufferPointer<Int16>, at now: TimeInterval) {
        guard !piece.isEmpty else { return }
        var sum = 0.0
        for x in piece { let v = Double(x); sum += v * v }
        let level = (sum / Double(piece.count)).squareRoot() / 32768
        let seconds = Double(piece.count) / Self.sampleRate
        lock.withLock {
            recentLevels.append(level)
            if recentLevels.count > 80 { recentLevels.removeFirst(recentLevels.count - 80) }
            let sorted = recentLevels.sorted(by: >)
            let fifth = max(1, sorted.count / 5)
            let voice = sorted.prefix(fifth).reduce(0, +) / Double(fifth)
            let hush = sorted.suffix(fifth).reduce(0, +) / Double(fifth)
            // Without a voice standing out of the hush: sound all along (a voice that hasn't
            // paused yet, or steady noise) counts, digital silence doesn't.
            let voiced = voice >= 0.001 && voice >= hush * 2.5
                ? level >= (voice * max(hush, voice / 30)).squareRoot()
                : level >= 0.002
            if voiced { voicedTotal += seconds }
            voicedMarks.append((now, voicedTotal))
            if let first = voicedMarks.first, now - first.at > 180 { voicedMarks.removeFirst(min(voicedMarks.count - 1, 50)) }
        }
    }

    /// No sound came from `start` until it came again (listening stopped and started again,
    /// to follow a recitation heard): the reciter went on meanwhile, so it counts as voice,
    /// not as a pause. (Counted as one, 6 s long, al-Mulk's 2nd ayah came 4.2 s late.) Sound
    /// may have come again before this is called: the seconds go in where the gap was, and
    /// what's noted after it moves up by them. Not over 15 s.
    func countAsVoice(since start: TimeInterval) {
        let now = SessionClock.now
        lock.withLock {
            let i = firstMark(after: start)
            guard i > 0 else { return }
            let before = voicedMarks[i - 1]
            let from = max(start, before.at)
            let until = i < voicedMarks.count ? voicedMarks[i].at : now
            let gap = until - from
            guard gap > 0, gap < 15 else { return }
            var later = i
            if before.at < from {
                voicedMarks.insert((from, before.total), at: i)
                later += 1
            }
            for k in later..<voicedMarks.count { voicedMarks[k].total += gap }
            voicedTotal += gap
            if later == voicedMarks.count { voicedMarks.append((now, voicedTotal)) }
        }
    }

    /// When the voice came back after its first pause at least `shortest` long from `start`
    /// on, if one came within `within` seconds of voice of it (see `voicePauses`).
    func voiceBack(afterPauseFrom start: TimeInterval, shortest: TimeInterval = 0.35, within: TimeInterval = 3) -> TimeInterval? {
        lock.withLock {
            guard let base = voicedTotalLocked(at: start) else { return nil }
            var quietFrom: (at: TimeInterval, total: TimeInterval)?
            var previous: (at: TimeInterval, total: TimeInterval)?
            for mark in voicedMarks[firstMark(after: start)...] {
                if let p = previous {
                    if mark.total > p.total {
                        if let q = quietFrom, p.at - q.at >= shortest { return p.at }
                        quietFrom = nil
                        if mark.total - base > within { return nil }
                    } else if quietFrom == nil {
                        quietFrom = p
                    }
                }
                previous = mark
            }
            return nil
        }
    }

    /// Seconds of voice heard from `start` to `end` (no further than the last sound heard:
    /// the sound stopping stops it too). Nil when `start` is before what's noted.
    func voicedSeconds(from start: TimeInterval, to end: TimeInterval) -> TimeInterval? {
        lock.withLock {
            guard end > start else { return 0 }
            guard let a = voicedTotalLocked(at: start), let b = voicedTotalLocked(at: end) else { return nil }
            return max(0, b - a)
        }
    }

    /// The seconds of voice heard in all by `time`. Nil when `time` is before what's noted.
    func voicedTotal(at time: TimeInterval) -> TimeInterval? {
        lock.withLock { voicedTotalLocked(at: time) }
    }

    /// Where clips were cut at a pause, the last minute, as the clips' words' times run, and
    /// how long the pause was by then.
    private var pauseCuts: [(at: TimeInterval, length: TimeInterval)] = []

    /// The first clip cut at a pause after `time` (as its words' times run), within `within`
    /// seconds: its words end before it, and the voice paused there (at least `length`).
    func pauseCut(after time: TimeInterval, within: TimeInterval = 10) -> (at: TimeInterval, length: TimeInterval)? {
        lock.withLock { pauseCuts.first { $0.at > time && $0.at <= time + within } }
    }

    /// The voice's pauses from `start` to now that it came back after, at least `shortest`
    /// long: for each, the seconds of voice from `anchor` to where it began (less than 0
    /// for one before it), and how long it was.
    func voicePauses(from start: TimeInterval, relativeTo anchor: TimeInterval, shortest: TimeInterval = 0.35) -> [RecitationFollow.VoicePause] {
        lock.withLock {
            guard let base = voicedTotalLocked(at: anchor) else { return [] }
            var out: [RecitationFollow.VoicePause] = []
            var quietFrom: (at: TimeInterval, total: TimeInterval)?
            var previous: (at: TimeInterval, total: TimeInterval)?
            for mark in voicedMarks[firstMark(after: start)...] {
                if let p = previous {
                    if mark.total > p.total {
                        // The voice again: after a pause long enough to count.
                        if let q = quietFrom, p.at - q.at >= shortest {
                            out.append(RecitationFollow.VoicePause(at: q.total - base, length: p.at - q.at))
                        }
                        quietFrom = nil
                    } else if quietFrom == nil {
                        quietFrom = p
                    }
                }
                previous = mark
            }
            return out
        }
    }

    /// A voice was heard in the last moment (`within` seconds before `now`): not the sound
    /// stopped, nor a pause.
    func voiceIsOn(at now: TimeInterval, within: TimeInterval = 0.4) -> Bool {
        lock.withLock {
            guard let last = voicedMarks.last, now - last.at < within else { return false }
            guard let before = voicedTotalLocked(at: now - within) else { return last.total > 0 }
            return last.total > before
        }
    }

    /// The index of the first mark after `time` (the count when there's none).
    private func firstMark(after time: TimeInterval) -> Int {
        var lo = 0, hi = voicedMarks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if voicedMarks[mid].at <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// `voicedTotal(at:)`, with the lock held.
    private func voicedTotalLocked(at time: TimeInterval) -> TimeInterval? {
        guard let first = voicedMarks.first, time >= first.at else { return nil }
        // The last mark at or before `time`.
        return voicedMarks[firstMark(after: time) - 1].total
    }

    /// Talk: a clip heard as made up or as nothing, sent while no other clip was cut since.
    private var heldOver: (seq: Int, samples: [Int16], sentAt: TimeInterval)?
    /// Talk: when it was last broken off (a clip let go as too quiet, the sound stopping,
    /// listening turned off). A voice held over from before then isn't carried past it.
    private var lastBreak: TimeInterval = 0

    /// Talk: a clip heard as made up, or as nothing, that has a voice in it (Whisper's
    /// "thanks for watching" for soft words after a silence): its voice, without the silence
    /// before it, goes again in front of the next clip, once, so what it said isn't lost.
    private func holdOver(_ clip: [Int16], seq: Int, sentAt: TimeInterval) {
        guard cutsAtPauses, keepsEverything else { return }
        let levels = Self.voiceAndFloor(clip)
        guard levels.voice >= 0.0012, levels.voice >= levels.floor * 2.5 else { return }
        let rate = Self.sampleRate
        let silence = Int(Self.hushAtStart(of: clip, span: clip.count) * rate)
        let voice = Array(clip[min(clip.count, max(0, silence - Int(0.3 * rate)))...].suffix(Int(6 * rate)))
        guard voice.count >= Int(0.5 * rate) else { return }
        lock.withLock { heldOver = (seq, voice, sentAt) }
    }

    /// Talk: a reply with nothing said in it (silence, or noise heard as words): the next
    /// clip is cut sooner (see `firstPhrases`). One, not two: the talk may have gone on
    /// meanwhile, and short clips in the middle of it are heard worse. After a real silence
    /// the next clip's own start says so (see `hushAtStart`).
    func startsAfresh() {
        lock.withLock { if cutsAtPauses { clipsThisRun = min(clipsThisRun, 1) } }
    }

    /// Talk: what's held since the last cut, once no sound has come for a moment (the
    /// phone's sound stops arriving in a silence; a video paused): sent now, rather than
    /// waiting for a pause that's never measured, then dropped as stale when sound returns.
    /// Called by the session several times a second. `flush`: sent at once, whatever is out
    /// (listening stopped: the last words said go in the transcript).
    func sendHeldTalk(at now: TimeInterval, flush: Bool = false) {
        let held: (clip: [Int16], end: TimeInterval, carried: Bool)? = lock.withLock {
            guard cutsAtPauses, keepsEverything, isWanted else { return nil }
            guard flush || (inFlight < maxInFlight && now - samplesEndClock > 0.7) else { return nil }
            // The clip before heard as made up (see `holdOver`): its voice goes with the rest,
            // or on its own, so the last words before the sound stopped aren't lost.
            var front: [Int16] = []
            if let over = heldOver, over.seq == sentCount, over.sentAt > lastBreak, now - over.sentAt < 15 { front = over.samples }
            let rest = unsent >= Int(0.5 * Self.sampleRate) ? min(samples.count, unsent) : 0
            guard rest > 0 || !front.isEmpty else { return nil }
            heldOver = nil
            let clip = front + Array(samples.suffix(rest))
            unsent = 0
            inFlight += 1
            // What's said after this silence starts afresh: its first phrases go sooner.
            clipsThisRun = 0
            lastSent = now
            return (clip, samplesEndClock, !front.isEmpty)
        }
        if let held { send(held.clip, endingAt: held.end, carried: held.carried) }
    }

    /// The middle of the quietest 150 ms from `start` to the end of `samples` (the end itself
    /// when there's less than that). A pause between words lasts that long; the hush of a
    /// consonant inside a word doesn't, so a clip isn't cut mid-word.
    static func quietestPoint(in samples: [Int16], from start: Int) -> Int {
        let frame = Int(sampleRate * 0.03), span = 5
        guard start >= 0, start + frame * span < samples.count else { return samples.count }
        var energies: [Int] = []
        var i = start
        while i + frame <= samples.count {
            var energy = 0
            for k in i..<(i + frame) {
                let x = Int(samples[k])
                energy += x * x
            }
            energies.append(energy)
            i += frame
        }
        var sum = energies.prefix(span).reduce(0, +)
        var best = sum, bestFirst = 0
        for first in 1..<max(1, energies.count - span + 1) {
            sum += energies[first + span - 1] - energies[first - 1]
            if sum < best { best = sum; bestFirst = first }
        }
        return start + bestFirst * frame + span * frame / 2
    }

    /// How long the end of `samples` has been a pause, in seconds (a multiple of 30 ms),
    /// judged against the voice in its last `span` samples (see `momentsAndQuiet`). Nil when
    /// there's no voice in the span (silence, or a steady hum).
    static func pauseAtEnd(of samples: [Int16], span: Int) -> TimeInterval? {
        guard let moments = momentsAndQuiet(of: samples, span: span) else { return nil }
        var frames = 0
        for level in moments.levels.reversed() {
            guard level < moments.quiet else { break }
            frames += 1
        }
        return Double(frames) * 0.03
    }

    /// How long the last `span` samples are silent before the first word, in seconds (a
    /// multiple of 30 ms): 0 when there's no voice in them to judge by. Silent is near the
    /// floor (the room's hiss, or the phone's digital silence), not merely under the voice:
    /// judged against the voice, a sentence's soft start counted as hush once louder words
    /// came after it, and was let go a little more at each look (3 s of speech after a
    /// pause were lost).
    static func hushAtStart(of samples: [Int16], span: Int) -> TimeInterval {
        guard let moments = momentsAndQuiet(of: samples, span: span) else { return 0 }
        let silent = min(moments.quiet, max(moments.hush * 3, 0.0015))
        var frames = 0
        for level in moments.levels {
            guard level < silent else { break }
            frames += 1
        }
        return Double(frames) * 0.03
    }

    /// The level of each 30 ms of the last `span` samples, and the level a moment is quiet
    /// under: the geometric mean of the voice (the loudest fifth of the moments) and the hush
    /// (the quietest fifth, taken as no less than a thirtieth of the voice: the phone's own
    /// sound is digital silence between words). Nil when no voice stands out of the hush.
    static func momentsAndQuiet(of samples: [Int16], span: Int) -> (levels: [Double], quiet: Double, hush: Double)? {
        let frame = Int(sampleRate * 0.03)
        let count = min(samples.count, span) / frame
        guard count >= 20 else { return nil }
        var levels: [Double] = []
        levels.reserveCapacity(count)
        var i = samples.count - count * frame
        while i + frame <= samples.count {
            var sum = 0.0
            for k in i..<(i + frame) { let x = Double(samples[k]); sum += x * x }
            levels.append((sum / Double(frame)).squareRoot() / 32768)
            i += frame
        }
        let sorted = levels.sorted(by: >)
        let fifth = max(1, count / 5)
        let voice = sorted.prefix(fifth).reduce(0, +) / Double(fifth)
        let hush = sorted.suffix(fifth).reduce(0, +) / Double(fifth)
        guard voice >= 0.001, voice >= hush * 2.5 else { return nil }
        return (levels, (voice * max(hush, voice / 30)).squareRoot(), hush)
    }

    /// `leadIn`: samples at the start that the clip before held already, sent for context;
    /// the server leaves out what was said in them.
    /// `carried`: it begins with the voice of a clip heard as made up (see `holdOver`).
    private func send(_ clip: [Int16], endingAt end: TimeInterval, leadIn: Int = 0, carried: Bool = false) {
        guard let base = CloudConfig.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("v1/transcribe"), resolvingAgainstBaseURL: false) else {
            lock.withLock { inFlight -= 1 }
            return
        }
        var query: [URLQueryItem] = []
        if let language { query.append(URLQueryItem(name: "language", value: language)) }
        let prompt = self.prompt
        let before = self.before
        if let prompt, !prompt.isEmpty { query.append(URLQueryItem(name: "prompt", value: prompt)) }
        if let title = songTitle, !title.isEmpty { query.append(URLQueryItem(name: "song", value: String(title.prefix(200)))) }
        if let before, !before.isEmpty { query.append(URLQueryItem(name: "before", value: String(before.prefix(200)))) }
        // Talk, not singing or a recitation: the server hears it with the engine best at talk
        // in its language (Scribe for Urdu and Hindi, Whisper where that's as good).
        if (cutsAtPauses && !followsRecitation) || (Self.recitationByScribe && keepsEverything && language == "ar") {
            query.append(URLQueryItem(name: "kind", value: "talk"))
        }
        if leadIn > 0 { query.append(URLQueryItem(name: "context", value: String(format: "%.2f", Double(leadIn) / Self.sampleRate))) }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else {
            lock.withLock { inFlight -= 1 }
            return
        }
        // The same clip heard as Arabic, without the hints in the spoken language.
        var arabic = components
        arabic.queryItems = (components.queryItems ?? []).filter { $0.name == "song" || $0.name == "context" || (Self.recitationByScribe && $0.name == "kind") }
            + [URLQueryItem(name: "language", value: "ar")]
        let arabicURL = language == "ar" ? nil : arabic.url
        // Captions: a late reply is still the words said, and later clips aren't waiting on it.
        var request = URLRequest(url: url, timeoutInterval: keepsEverything ? 40 : 20)
        request.httpMethod = "POST"
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        request.httpBody = Self.wav(Self.withoutBass(clip))
        // How loud the new sound is (not the lead-in, heard already).
        let fresh = leadIn > 0 ? Array(clip[min(leadIn, clip.count)...]) : clip
        var sum = 0.0
        for sample in fresh { let x = Double(sample); sum += x * x }
        let rms = (sum / Double(max(1, fresh.count))).squareRoot() / 32768
        // Near silence (a pause, a quiet bridge): the hearing engines make words up in it.
        let levels = hearsQuietSpeech ? Self.voiceAndFloor(fresh) : (voice: 0.0, floor: 0.0)
        let voice = levels.voice, hush = levels.floor
        // A quiet voice still rises well above the hush between its words; room tone and
        // hum stay level.
        // (A soft voice in a video, its pauses digital silence, is as low as 0.0012. Someone
        // speaking softly across a room is under 3 times the hiss between their words;
        // steady hiss or hum on its own stays under 1.5.)
        let risesFromHush = voice >= 0.0012 && voice >= hush * 2.5
        guard rms >= 0.006 || voice >= Self.quietVoice || risesFromHush else {
            print("[Undersong] singing online: clip too quiet (level \(String(format: "%.3f", rms)), voice \(String(format: "%.3f", voice)), hush \(String(format: "%.4f", hush))), not sent")
            // Look again in a second rather than a whole clip's time: someone starting to
            // speak after a pause is heard as soon as there's enough of it.
            let again = clipSeconds - 1
            lock.withLock {
                inFlight -= 1
                if keepsEverything {
                    lastSent -= again
                    // Talk: a silence, so what's said next starts afresh (its first phrases
                    // go sooner, rather than waiting for a full one after the pause).
                    clipsThisRun = cutsAtPauses ? 0 : max(0, clipsThisRun - 1)
                    heldOver = nil
                    lastBreak = SessionClock.now
                }
            }
            return
        }
        print("[Undersong] singing online: sending \(clip.count) samples (\(request.httpBody?.count ?? 0) bytes), level \(String(format: "%.3f", rms))\(leadIn > 0 ? String(format: ", lead-in %.1f s", Double(leadIn) / Self.sampleRate) : "")")
        let auto = language == nil
        if !auto, probesLanguage {
            // UnderSong: its first clips too, so a recitation is known within seconds.
            let due: Bool = lock.withLock {
                guard end - lastProbe >= Self.probeEvery || (!keepsEverything && (clipsThisRun <= 3 || probesEachClip)) else { return false }
                lastProbe = end
                return true
            }
            // UnderSong listens for a recitation by hearing the clip as Arabic too, rather than
            // only in whatever language Whisper makes of it (a melodic recitation came back as
            // "en 40%", "en 57%", and the sung language writes it out in Devanagari). Heard in
            // its own language as well: words heard as Arabic aren't Arabic words (Whisper
            // told to hear Arabic translates a Hindi song into it), but an Arabic song unnamed
            // was written out as Hindi heard in Urdu letters.
            if due {
                let from = end - latency - Double(clip.count) / Self.sampleRate
                probeLanguage(request.httpBody, base: base)
                if !keepsEverything, language != "ar" {
                    probeLanguage(request.httpBody, base: base, asArabic: true, span: (from, end - latency))
                }
            }
        }
        let start = end - latency - Double(clip.count) / Self.sampleRate
        let samplesSent = clip.count - leadIn
        let sentAt = SessionClock.now
        let seq: Int = lock.withLock {
            sentCount += 1
            return sentCount
        }
        // Captions: a slow reply is raced by Whisper alone after a few seconds.
        let hedge: TimeInterval? = keepsEverything ? Self.hedgeAfter : nil
        let arabicRequest: URLRequest? = arabicURL.map { url in
            var again = request
            again.url = url
            return again
        }
        // Near a recitation, and for the first clips after a silence (Capiche is opened on a
        // recitation as often as on a talk), the clip is heard as Arabic at the same time,
        // rather than once the first reply turns out recited: the ayah is placed a round trip
        // (2 to 3 s) sooner. Let go when the first reply isn't the Quran.
        let early = lock.withLock { clipsThisRun <= 2 }
        let speculates = rehearsQuran && (recitationNearby || expectsAyah || early)
        let speculative: Task<(Data, Int, Bool)?, Never>? = speculates
            ? arabicRequest.map { again in Task { await Self.reply(to: again, hedgeAfter: hedge) } } : nil
        Task { [weak self] in
            // What to pass on, once every clip sent before this one has been.
            var pass: (() -> Void)?
            defer { self?.answer(seq, pass) }
            // Not wanted after all (the first reply isn't recited, or failed): let it go.
            defer { speculative?.cancel() }
            let askedAt = SessionClock.now
            guard let (data, status, hedged) = await Self.reply(to: request, hedgeAfter: hedge) else {
                self?.noteFailure("network", samples: samplesSent, seq: seq)
                return
            }
            guard status == 200, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                self?.noteFailure("HTTP \(status) \(String(data: data, encoding: .utf8)?.prefix(100) ?? "")", samples: status == 413 ? 0 : samplesSent, seq: seq)
                return
            }
            self?.lock.withLock { self?.failures = 0 }
            // Answered by the hedge: the first choice was slow still. (Taken as Whisper's
            // answer, the next clips weren't raced, and one Scribe reply took 19 s.)
            if let engine = body["engine"] as? String {
                let slow = hedged || engine != "whisper"
                if hedged { print(String(format: "[Undersong] singing online: answered by the Whisper race after %.1f s", SessionClock.now - askedAt)) }
                Self.engineLock.withLock { Self.firstChoiceIsSlow = slow }
            }
            var used = body
            var text = (body["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // Why Scribe didn't answer a talk clip, or that its words were written again in Urdu letters.
            let why = [body["scribeSkipped"] as? String, body["rewritten"] as? String].compactMap { $0 }.map { ", " + $0 }.joined()
            print("[Undersong] singing online (\(body["engine"] as? String ?? "?"), \(body["language"] as? String ?? "?")\(why)): \(text.prefix(80))")
            // The language wasn't known, and Whisper heard one the listener reads in other
            // letters (Urdu heard as Hindi): heard again in the listener's.
            if auto, let heardCode = body["language"] as? String, let wanted = self?.hearsAs[heardCode], wanted != heardCode {
                var again = request
                var asWanted = components
                asWanted.queryItems = (components.queryItems ?? []).filter { $0.name != "language" } + [URLQueryItem(name: "language", value: wanted)]
                again.url = asWanted.url
                if let (data, status, _) = await Self.reply(to: again, hedgeAfter: hedge), status == 200,
                   let heard = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let wantedText = (heard["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    print("[Undersong] singing online: heard as \(heardCode), again as \(wanted): \(wantedText.prefix(80))")
                    used = heard
                    used["language"] = heardCode
                    used["languageProbability"] = body["languageProbability"]
                    text = wantedText
                }
            }
            // A recitation heard in another language (Urdu letters, or half of it lost): heard
            // again as Arabic, and that's what's used. Near a recitation, a clip with sound in
            // it that comes back as a word or two (a short ayah between translations, which
            // Urdu hearing drops: "سنقرئك فلا تنسى" came back as "لب") is heard again too.
            let nearby = self?.recitationNearby ?? false
            let sparse = nearby && clip.count >= 3 * Int(Self.sampleRate) && text.split(separator: " ").count <= 2
            let ayahDue = (self?.expectsAyah ?? false) && !text.isEmpty && clip.count >= 2 * Int(Self.sampleRate)
            let rehears = self?.rehearsQuran ?? false
            if let arabicRequest, rehears, sparse || ayahDue || !text.isEmpty && self?.looksQuranic?(text, nearby) == true {
                // An ayah in the first reply (in Urdu's letters, say) is lined up with the Quran
                // now, while it's heard again: with an Arabic hearing under way already too, which
                // can be slower (Minshawi's "تبارك الذي بيده الملك", answered in Arabic at 9.3 s,
                // waited for its hearing as Arabic till 16.6, and al-Mulk 1 was placed at 17.3,
                // after the 2nd had begun). Its words are kept once (see `noteRecited`).
                if !text.isEmpty, self?.isRecitation?(text) == true {
                    let words = Self.words(in: used, text: text, clipStart: start, clipEnd: start + Double(clip.count) / Self.sampleRate)
                    if !words.isEmpty { self?.onArabic?(words) }
                }
                var reheard: (Data, Int, Bool)?
                if let speculative { reheard = await speculative.value } else { reheard = await Self.reply(to: arabicRequest, hedgeAfter: hedge) }
                if let (data, status, _) = reheard, status == 200,
                   let heard = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let arabicText = (heard["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !arabicText.isEmpty,
                   !Self.isMadeUp(arabicText), !Self.mixesScripts(arabicText) {
                    if self?.isRecitation?(arabicText) ?? true {
                        print("[Undersong] singing online: heard again as Arabic: \(arabicText.prefix(80))")
                        used = heard
                        text = arabicText
                    } else {
                        print("[Undersong] singing online: heard again as Arabic, partly recited: \(arabicText.prefix(80))")
                        let words = Self.words(in: heard, text: arabicText, clipStart: start, clipEnd: start + Double(clip.count) / Self.sampleRate)
                        if !words.isEmpty { self?.onArabic?(words) }
                    }
                }
            }
            // Sent with no language: Whisper said which one it heard.
            if auto, self?.probesLanguage == true,
               let heard = body["language"] as? String, !text.isEmpty {
                self?.onLanguage?(heard, (body["languageProbability"] as? NSNumber)?.doubleValue, text)
            }
            // Whisper's made-up sign-offs over music ("ご視聴ありがとうございました"), or the word
            // list it was given read back in its own order: not singing.
            let echo = self?.checksPromptEcho ?? true
            let sure = (used["languageProbability"] as? NSNumber)?.doubleValue
            let captions = self?.keepsEverything ?? false
            if Self.isMadeUp(text) || Self.isOnlyMusicTag(text) || Self.mixesScripts(text) || (echo && Self.repeatsPrompt(text, prompt: prompt))
                || Self.loopsOverQuiet(text, level: rms) || Self.isStockAlone(text, level: rms, languageProbability: sure)
                || (captions && Self.echoes(text, before: before)) {
                print("[Undersong] singing online: ignored a made-up phrase")
                // Made up over silence or noise: what's said next starts afresh. A voice in it
                // (soft words after a silence) goes again with the next clip.
                self?.startsAfresh()
                if !carried { self?.holdOver(fresh, seq: seq, sentAt: sentAt) }
                return
            }
            let words = Self.words(in: used, text: text, clipStart: start, clipEnd: start + Double(clip.count) / Self.sampleRate)
            if !words.isEmpty {
                pass = { [weak self] in self?.onWords?(words) }
            } else {
                self?.startsAfresh()
                if !carried { self?.holdOver(fresh, seq: seq, sentAt: sentAt) }
            }
        }
    }

    /// The online listener first tries the clearest hearing there is, which can take 20 s
    /// and more when it's busy; Whisper alone (`engine=whisper`) answers in a second or two.
    /// (Test builds take it from UNDERSONG_HEDGE_AFTER: Whisper's answer is the worse one in
    /// Urdu, Hindi, Punjabi and Farsi, so how often it wins matters there.)
    static let hedgeAfter: TimeInterval = {
        #if DEBUG
        if let given = ProcessInfo.processInfo.environment["UNDERSONG_HEDGE_AFTER"].flatMap(Double.init), given >= 1 { return given }
        #endif
        return 5
    }()
    private static let engineLock = NSLock()
    /// Whether the server's own choice of engine answered as the slower one last time. Not
    /// until a reply says so: while the server is waking up, racing Whisper with itself only
    /// doubled the load (the first replies took 10 s).
    nonisolated(unsafe) private static var firstChoiceIsSlow = false
    /// The Whisper race goes on connections of its own: a request stuck on the shared ones
    /// (every clip sent in the first 10 s of a run timed out at 20 s, the race too) doesn't
    /// take its race down with it.
    private static let racerSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// The reply, its status, and whether Whisper alone answered it as the hedge. With
    /// `hedgeAfter`, the same request goes to Whisper alone if there's no answer by then, and
    /// the first good answer is used.
    /// `always`: raced whatever engine answered last (a check heard by Scribe while the
    /// clips themselves go to Whisper).
    static func reply(to request: URLRequest, hedgeAfter delay: TimeInterval?, always: Bool = false) async -> (Data, Int, Bool)? {
        func fetch(_ r: URLRequest, via session: URLSession = .shared, again: Bool = true) async -> (Data, Int)? {
            do {
                let (data, response) = try await session.data(for: r)
                return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
            } catch {
                let e = error as NSError
                // A racer let go once the other answered isn't a failure worth noting.
                if !(e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled) {
                    print("[Undersong] singing online: request error \(e.domain) \(e.code): \(e.localizedDescription)")
                }
                // The connection dropped under it ("the network connection was lost"): sent
                // again at once, on a new one. The first clips of two runs in three were lost so
                // as the server woke, and the surah was found from the next clip, 5 s later.
                if again, e.domain == NSURLErrorDomain, e.code == NSURLErrorNetworkConnectionLost, !Task.isCancelled {
                    return await fetch(r, via: session, again: false)
                }
                return nil
            }
        }
        // Only while the server's first choice is the slower engine: when it's Whisper
        // already, a second request would only add to its load.
        let racing = always || engineLock.withLock { firstChoiceIsSlow }
        guard let delay, racing, let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !(parts.queryItems ?? []).contains(where: { $0.name == "engine" }) else { return await fetch(request).map { ($0.0, $0.1, false) } }
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "engine", value: "whisper")]
        var whisper = request
        whisper.url = parts.url
        return await withTaskGroup(of: (Data, Int, Bool)?.self) { group in
            group.addTask { await fetch(request).map { ($0.0, $0.1, false) } }
            group.addTask {
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return nil }
                return await fetch(whisper, via: Self.racerSession).map { ($0.0, $0.1, true) }
            }
            var result: (Data, Int, Bool)?
            for await answer in group {
                if let answer, answer.1 == 200 {
                    result = answer
                    break
                }
                if result == nil { result = answer }
            }
            group.cancelAll()
            return result
        }
    }

    /// A clip's reply came (or failed): its words are passed on once every clip sent before
    /// it has been, or once it has waited `waitForOrder` for a slower one, which is let go.
    /// A recitation's words carry their own times: one let go, come at last, is passed on
    /// still (only talk is left out, so the transcript keeps its order).
    private func answer(_ seq: Int, _ pass: (() -> Void)?) {
        let now = SessionClock.now
        var late = false
        let recited = recitationNearby || recitationLikely
        let ready: [() -> Void] = lock.withLock {
            inFlight = max(0, inFlight - 1)
            guard seq > passedOn else {
                late = pass != nil
                return recited && seq >= firstOfRun ? pass.map { [$0] } ?? [] : []
            }
            answered[seq] = (now, pass ?? {})
            return readyLocked(at: now)
        }
        if late {
            print(recited ? "[Undersong] singing online: a reply came after later ones were shown: passed on (a recitation)"
                : "[Undersong] singing online: a reply came after later ones were shown: left out")
        }
        for p in ready { p() }
    }

    /// Listening restarted (UnderSong turning to a recitation it heard, or back to songs):
    /// the clips still out from before hold up none of the new ones' replies, and are left
    /// out when they come. (A song clip sent 0.3 s before UnderSong turned to Al-Fatiha took
    /// Whisper 9.9 s, and held the recitation's next four replies until it came.)
    func letGoClipsInFlight() {
        lock.withLock {
            passedOn = sentCount
            answered.removeAll()
            firstOfRun = sentCount + 1
        }
    }

    /// Replies held for a slower one sent before them, once that's waited `waitForOrder`: passed
    /// on now, not when the next reply comes. Called every tick while captioning.
    func passOverdue() {
        let ready: [() -> Void] = lock.withLock { answered.isEmpty ? [] : readyLocked(at: SessionClock.now) }
        for p in ready { p() }
    }

    /// How long a reply waits for a slower one sent before it. While a recitation is heard,
    /// its words are wanted as they come: Al-Fatiha's 4th and 5th ayahs waited 12 s for a
    /// clip sent before them, and the card came at 31.5 s, 4 s into the 6th.
    private var waitForOrder: TimeInterval { recitationNearby || recitationLikely ? 4 : Self.orderWait }

    /// The replies that can be passed on, in order (see `answer`), with the lock held.
    private func readyLocked(at now: TimeInterval) -> [() -> Void] {
        if let oldest = answered.values.map({ $0.at }).min(), now - oldest > waitForOrder,
           let first = answered.keys.min(), first > passedOn + 1 {
            print("[Undersong] singing online: clips \(passedOn + 1)–\(first - 1) let go after \(Int(waitForOrder)) s: the ones after them are passed on")
            passedOn = first - 1
        }
        var out: [() -> Void] = []
        while let next = answered.removeValue(forKey: passedOn + 1) {
            passedOn += 1
            out.append(next.pass)
        }
        return out
    }

    /// The clip once more, with no language and no hints, only to hear which language it's in.
    /// `asArabic`: heard as Arabic instead, by the engine best at it (Scribe: a recitation's
    /// words back in about a second, where Whisper's three checks of each clip took 3 to 6 s
    /// and Ayat al-Kursi was found at 14 s), raced by Whisper after 3 s.
    private func probeLanguage(_ wav: Data?, base: URL, asArabic: Bool = false, span: (TimeInterval, TimeInterval) = (0, 0)) {
        guard let wav, var components = URLComponents(url: base.appendingPathComponent("v1/transcribe"), resolvingAgainstBaseURL: false) else { return }
        components.queryItems = asArabic ? [URLQueryItem(name: "kind", value: "talk"), URLQueryItem(name: "language", value: "ar")]
            : [URLQueryItem(name: "engine", value: "whisper")]
        guard let url = components.url else { return }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        request.httpBody = wav
        let sentAt = SessionClock.now
        Task { [weak self] in
            let kind = asArabic ? "Arabic" : "language"
            let answer: (Data, Int, Bool)?
            if asArabic {
                answer = await Self.reply(to: request, hedgeAfter: 3, always: true)
            } else {
                answer = (try? await URLSession.shared.data(for: request)).map { ($0.0, ($0.1 as? HTTPURLResponse)?.statusCode ?? 0, false) }
            }
            guard let (data, status, _) = answer else {
                print(String(format: "[Undersong] singing online: the %@ check failed (network) after %.1f s", kind, SessionClock.now - sentAt))
                return
            }
            guard status == 200,
                  let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let heard = asArabic ? "ar" : (body["language"] as? String) else {
                print(String(format: "[Undersong] singing online: the %@ check answered HTTP %d after %.1f s", kind, status, SessionClock.now - sentAt))
                return
            }
            let text = ((body["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !Self.isMadeUp(text), !Self.loops(text) else {
                print(String(format: "[Undersong] singing online: the %@ check heard nothing to use after %.1f s", kind, SessionClock.now - sentAt))
                return
            }
            let probability = (body["languageProbability"] as? NSNumber)?.doubleValue
            print(asArabic ? String(format: "[Undersong] singing online: the clip heard as Arabic (%@, %.1f s): ", body["engine"] as? String ?? "?",
                                    SessionClock.now - sentAt) + text.prefix(60)
                  : "[Undersong] singing online: the clip sounds like \(heard)\(probability.map { String(format: " (%.0f%%)", $0 * 100) } ?? "")")
            if asArabic { self?.onArabicProbe?(text, span.0, span.1) } else { self?.onLanguage?(heard, probability, text) }
        }
    }

    /// One word over and over ("هم هم هم…"): Whisper looping, not words heard.
    static func loops(_ text: String) -> Bool {
        let words = TextNormalizer.tokens(text)
        guard words.count >= 4 else { return false }
        let most = Dictionary(grouping: words, by: { $0 }).values.map(\.count).max() ?? 0
        return Double(most) / Double(words.count) > 0.5
    }

    static let madeUpPhrases = ["ご視聴ありがとうございました", "ご覧いただきありがとうございます", "チャンネル登録",
                                "thank you for watching", "thanks for watching", "please subscribe", "subscribe to",
                                "subtitles by", "amara.org", "字幕", "спасибо за просмотр", "продолжение следует",
                                "देखने के लिए धन्यवाद", "सब्सक्राइब",
                                // Arabic and Urdu: "subscribe to the channel", "thanks for watching",
                                // and a subtitler's credit Whisper learnt from films.
                                "اشتركوا في القناة", "اشترك في القناة", "الاشتراك في القناة", "شكرا للمشاهدة",
                                "شكرا على المشاهدة", "نانسي قنقر", "المترجم للقناة", "سبسکرائب", "سبسکرائیب",
                                // Subtitle credits and sign-offs in the other languages heard.
                                "altyazı m.k", "izlediğiniz için teşekkür", "abone olmayı unutmayın", "sous-titres réalisés",
                                "sous-titrage", "merci d'avoir regardé", "subtítulos realizados", "subtitulado por",
                                "gracias por ver el video", "legendas pela comunidade", "obrigado por assistir",
                                "시청해주셔서 감사합니다", "구독과 좋아요", "mbc 뉴스", "请不吝点赞", "订阅", "субтитры сделал",
                                "субтитры создавал", "редактор субтитров", "terima kasih telah menonton",
                                "دیکھنے کا شکریہ", "obuna bo'ling"]

    /// What Whisper writes for a clip with no voice in it, on its own: "Thank you.", "you".
    static let stockAlone = ["thank you", "thanks", "you", "bye", "thank you very much", "teşekkürler",
                             "teşekkür ederim", "merci", "gracias", "obrigado", "شكرا", "спасибо", "감사합니다",
                             "谢谢", "ありがとうございました", "terima kasih"].map(TextNormalizer.normalize)

    /// A stock phrase alone, from a clip Whisper wasn't sure held speech (its language
    /// guess unsure) or that was barely there: made up, though the words are real ones.
    static func isStockAlone(_ text: String, level: Double, languageProbability: Double?) -> Bool {
        let folded = TextNormalizer.normalize(text)
        if noiseAlone.contains(folded) { return true }
        guard stockAlone.contains(folded) else { return false }
        return level < 0.01 || (languageProbability ?? 1) < 0.5
    }

    /// What Whisper writes for music or noise with no voice ("موسیقی", "music", and a
    /// string it gives for plain noise): never a clip's only words when someone speaks.
    static let noiseAlone = ["music", "موسیقی", "موسيقى", "موسیقی ملایم", "pym jbz"].map(TextNormalizer.normalize)

    /// Whisper, given the last line as context, writes it (or its end) again over a clip
    /// with no clear voice: the whole clip a run of that line's words in its order.
    static func echoes(_ text: String, before: String?) -> Bool {
        guard let before else { return false }
        let heard = TextNormalizer.tokens(text), last = TextNormalizer.tokens(before)
        guard heard.count >= 2, heard.count <= last.count else { return false }
        for i in 0...(last.count - heard.count) where Array(last[i..<(i + heard.count)]) == heard { return true }
        return false
    }

    /// One or two words over and over ("झाल झाल झाल झाल") from a quiet clip: the engine
    /// looping on nothing. A loud clip can really be a chorus ("haare haare haare").
    static func loopsOverQuiet(_ text: String, level: Double) -> Bool {
        let tokens = TextNormalizer.tokens(text)
        guard tokens.count >= 3 else { return false }
        let distinct = Set(tokens).count
        if distinct <= 2, level < 0.03 { return true }
        // A long run of one word is a loop at any level.
        return tokens.count >= 8 && Double(distinct) / Double(tokens.count) < 0.2
    }

    /// Whisper sometimes writes out its prompt when it hears no voice. The prompt is the
    /// song's words in alphabetical order, so a run of them in that order is the prompt.
    static func repeatsPrompt(_ text: String, prompt: String?) -> Bool {
        guard let prompt, !prompt.isEmpty else { return false }
        let order = Dictionary(TextNormalizer.tokens(prompt).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let positions = TextNormalizer.tokens(text).compactMap { order[$0] }
        guard positions.count >= 5 else { return false }
        let rising = zip(positions, positions.dropFirst()).filter { $0 < $1 }.count
        return Double(rising) >= Double(positions.count - 1) * 0.8
    }

    /// Whisper's tag for sound without words, written as the whole clip: "موسیقی", "[Music]",
    /// "(موسيقى)". As a word in a sentence it's real and stays.
    static func isOnlyMusicTag(_ text: String) -> Bool {
        let words = TextNormalizer.tokens(text)
        return !words.isEmpty && words.count <= 2
            && words.allSatisfy { ["موسیقی", "music", "musique", "musica", "संगीत", "شکرا", "شکریه"].contains($0) }
    }

    /// A word written half in Arabic letters and half in Latin ones ("الصلاةittية"): Whisper
    /// making something up over a pause.
    static func mixesScripts(_ text: String) -> Bool {
        text.split(separator: " ").contains { word in
            let scalars = word.unicodeScalars
            return scalars.contains { (0x0600...0x06FF).contains($0.value) }
                && scalars.contains { (0x41...0x5A).contains($0.value) || (0x61...0x7A).contains($0.value) }
        }
    }

    /// The phrases with letter shapes and marks folded ("شكراً" as "شكرا").
    private static let madeUpFolded = madeUpPhrases.map(TextNormalizer.normalize).filter { !$0.isEmpty }

    static func isMadeUp(_ text: String) -> Bool {
        let t = text.lowercased(), folded = TextNormalizer.normalize(text)
        return madeUpPhrases.contains { t.contains($0) } || madeUpFolded.contains { folded.contains($0) }
    }

    /// The heard words with their times: Whisper's own word times when it gave them, else
    /// its phrase times, else spread evenly over the clip.
    static func words(in body: [String: Any], text: String, clipStart: TimeInterval, clipEnd: TimeInterval) -> [HeardWord] {
        if let timed = body["words"] as? [[String: Any]], !timed.isEmpty {
            let words = timed.compactMap { w -> HeardWord? in
                guard let text = w["w"] as? String, let s = (w["s"] as? NSNumber)?.doubleValue else { return nil }
                return HeardWord(text: text, time: clipStart + s)
            }
            if !words.isEmpty { return words }
        }
        if let segments = body["segments"] as? [[String: Any]], !segments.isEmpty {
            let words = segments.flatMap { seg -> [HeardWord] in
                guard let t = seg["t"] as? String, let s = (seg["s"] as? NSNumber)?.doubleValue else { return [] }
                let e = (seg["e"] as? NSNumber)?.doubleValue ?? s
                return OnDeviceSpeechWords.spread(t, from: clipStart + s, to: clipStart + max(s, e))
            }
            if !words.isEmpty { return words }
        }
        return OnDeviceSpeechWords.spread(text, from: clipStart, to: clipEnd)
    }

    /// `samples`: the failed clip's length, sent again with the next one (captions), when
    /// no clip has been cut since: the next one then starts where it did. (A clip already
    /// out after it holds the sound that followed, not the failed clip's.)
    private func noteFailure(_ why: String, samples count: Int = 0, seq: Int? = nil) {
        let n: Int = lock.withLock {
            failures += 1
            if keepsEverything, seq == nil || seq == sentCount { unsent += count }
            return failures
        }
        if n <= 3 || n % 10 == 0 { print("[Undersong] singing online failed (\(n)): \(why)") }
    }

    /// A voice heard from across a room is quiet overall, its words louder than the pauses
    /// around them: the level of the loudest fifth of the clip's 30 ms moments.
    static func voiceLevel(_ clip: [Int16]) -> Double { voiceAndFloor(clip).voice }

    /// The loudest fifth of the clip's 30 ms moments (the voice) and the quietest fifth
    /// (the hush between words, or the room).
    static func voiceAndFloor(_ clip: [Int16]) -> (voice: Double, floor: Double) {
        let frame = Int(sampleRate * 0.03)
        guard clip.count >= frame * 5 else { return (0, 0) }
        var levels: [Double] = []
        levels.reserveCapacity(clip.count / frame)
        var i = 0
        while i + frame <= clip.count {
            var sum = 0.0
            for k in i..<(i + frame) { let x = Double(clip[k]); sum += x * x }
            levels.append((sum / Double(frame)).squareRoot() / 32768)
            i += frame
        }
        let sorted = levels.sorted(by: >)
        let fifth = max(1, levels.count / 5)
        let loudest = sorted.prefix(fifth), quietest = sorted.suffix(fifth)
        return (loudest.reduce(0, +) / Double(loudest.count), quietest.reduce(0, +) / Double(quietest.count))
    }

    /// Room hush on the mic stays under this in its loudest moments; a voice across a
    /// table is over it.
    static let quietVoice = 0.012

    /// Takes out the bass below the voice (a remix's 808s and kick drum), which drowns the
    /// singing for the listener online, and evens the level out. Two passes of a 2nd-order
    /// Butterworth high-pass at 160 Hz, then the loudest peak brought to 90 %.
    static func withoutBass(_ clip: [Int16]) -> [Int16] {
        guard !clip.isEmpty else { return clip }
        let sqrt2 = 2.0.squareRoot()
        let w = tan(Double.pi * 160 / sampleRate)
        let k = 1 / (1 + sqrt2 * w + w * w)
        let b0 = k, b1 = -2 * k, b2 = k
        let a1 = 2 * (w * w - 1) * k, a2 = (1 - sqrt2 * w + w * w) * k
        var x = clip.map { Double($0) }
        for _ in 0..<2 {
            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            for i in x.indices {
                let x0 = x[i]
                let y0 = b0 * x0 + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1; x1 = x0; y2 = y1; y1 = y0
                x[i] = y0
            }
        }
        let peak = x.reduce(0) { max($0, abs($1)) }
        let gain = peak > 1 ? min(8, 0.9 * 32767 / peak) : 1
        return x.map { Int16(max(-32767, min(32767, $0 * gain))) }
    }

    /// 16-bit mono PCM WAV.
    static func wav(_ samples: [Int16]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let bytes = UInt32(samples.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes)
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes)
        samples.withUnsafeBufferPointer { d.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: $0.count * 2)) }
        return d
    }
}

/// Spreads a transcript's words evenly over the audio it came from.
enum OnDeviceSpeechWords {
    static func spread(_ text: String, from start: TimeInterval, to end: TimeInterval) -> [HeardWord] {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parts.isEmpty else { return [] }
        let step = max(0, end - start) / Double(parts.count)
        return parts.enumerated().map { HeardWord(text: $1, time: start + step * Double($0)) }
    }
}

/// Asks the backend which songs have these sung lines (`POST /v1/identify`). Lyrics
/// databases only search titles, so this is how sung words become a song name. The
/// answers are guesses: callers check each against its real lyrics.
enum SongSuggester {
    static func suggest(text: String, language: String?) async -> [SongIdentity] {
        guard let base = CloudConfig.baseURL else { return [] }
        var request = URLRequest(url: base.appendingPathComponent("v1/identify"), timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text, "language": language ?? ""])
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch {
            print("[Undersong] song suggestions failed: \(error.localizedDescription)")
            return []
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let songs = body["songs"] as? [[String: Any]] else {
            print("[Undersong] song suggestions failed: HTTP \(status) \(String(data: data, encoding: .utf8)?.prefix(120) ?? "")")
            return []
        }
        let found = songs.compactMap { s -> SongIdentity? in
            guard let title = s["title"] as? String, !title.isEmpty else { return nil }
            return SongIdentity(title: title, artist: s["artist"] as? String ?? "")
        }
        print("[Undersong] songs with these words: \(found.map { "\($0.title) / \($0.artist)" }.joined(separator: "; "))")
        return found
    }
}

/// Where talk clips end (captions): none shorter than `shortest` seconds; until
/// `longPauseUntil` a clip waits for a pause of `longPause` (a sentence ending, a breath),
/// then one of `shortPause` will do, and at `longest` it's cut at its quietest moment anyway.
/// Test builds take others from UNDERSONG_PHRASE_CUTS, "4,8,12,0.5,0.25" in that order.
struct PhraseCuts: Sendable {
    var shortest: TimeInterval = 4
    var longPauseUntil: TimeInterval = 8
    var longest: TimeInterval = 12
    var longPause: TimeInterval = 0.5
    var shortPause: TimeInterval = 0.25

    static var current: PhraseCuts { given(in: "UNDERSONG_PHRASE_CUTS") ?? PhraseCuts() }

    /// Test builds: cuts from an environment variable, "shortest,longPauseUntil,longest,longPause,shortPause".
    static func given(in variable: String) -> PhraseCuts? {
        #if DEBUG
        if let given = ProcessInfo.processInfo.environment[variable] {
            let values = given.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if values.count == 5, values[0] >= 1, values[0] <= values[1], values[1] <= values[2], values[2] <= CloudSinging.longestClip {
                print("[Undersong] \(variable): \(given)")
                return PhraseCuts(shortest: values[0], longPauseUntil: values[1], longest: values[2], longPause: values[3], shortPause: values[4])
            }
        }
        #endif
        return nil
    }
}
