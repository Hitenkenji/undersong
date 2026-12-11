import AVFoundation
import Foundation
import NaturalLanguage
import Observation
import SwiftData
import UIKit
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
    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { print("[Undersong] phase \(oldValue) -> \(phase)") } }
    }
    private(set) var song: SongIdentity?
    private(set) var artworkURL: URL?
    private(set) var lyrics: Lyrics?
    private(set) var position: LyricsTracker.Position?
    private(set) var level: Float = 0
    private(set) var isTranslating = false
    private(set) var translationError: String?
    /// One-line status such as "Skipped ahead: a shorter edit of the song".
    private(set) var syncNote: String?
    /// Set while iOS has the microphone for something else, usually a phone or FaceTime call.
    /// Lyrics keep running on their timing (and Apple Music) and listening resumes by itself.
    private(set) var micPause: MicPause?
    enum MicPause: Equatable { case onCall, busy }
    /// The mic was refused while watching a video in the app's own player: only the
    /// video's own captions are written out (they need no mic).
    private(set) var micRefused = false
    /// True while screen reading hands over the phone's own sound (used instead of the mic).
    private(set) var hearsPhoneSound = false
    /// The pause to show: none while the phone's own sound keeps Undersong listening.
    var shownPause: MicPause? { hearsPhoneSound ? nil : micPause }
    /// How old the sound we hear is, from whichever source is in use.
    private var soundLatency: TimeInterval { hearsPhoneSound ? appAudio.latency : audio.inputLatency }
    /// Whether anything is being heard: the mic, or the phone's own sound.
    private var hearing: Bool { micPause == nil || hearsPhoneSound }
    var showPaywall = false
    private(set) var paywallReason: PaywallView.Reason = .upgrade

    var isActive: Bool { phase != .idle && phase != .limitReached && !isFailed }
    private var isFailed: Bool { if case .failed = phase { true } else { false } }

    /// nil during an intro or instrumental break (`isMusicBreak`), so no stale line stays up.
    var currentLine: LyricLine? {
        guard let p = position, !p.isBreak else { return nil }
        return lyrics?.lines[safe: p.lineIndex].map(display)
    }
    /// The line after the current one; during a break, the one coming up.
    var nextLine: LyricLine? {
        guard let p = position else { return nil }
        let index = p.isBreak ? p.upcomingLineIndex : p.lineIndex + 1
        return index.flatMap { lyrics?.lines[safe: $0] }.map(display)
    }
    // MARK: Source labels (most accurate first; see SourceLadder)

    /// Which kind of lyrics are on screen, and from where ("LRCLIB", "Saved"…).
    private var songSources: [String: (kind: LyricsSourceKind, name: String)] = [:]
    private var songEngines: [String: TranslationEngine] = [:]
    /// Set while transcribing: captions read off the screen beat what the mic hears.
    private var lastScreenCaptionAt: TimeInterval = 0

    var lyricsSource: (kind: LyricsSourceKind, name: String)? {
        if quranFollow != nil { return nil }
        if phase == .transcribing {
            if playerCaptionsFlowing { return (.captions, "YouTube") }
            return SessionClock.now - lastScreenCaptionAt < 20 ? (.captions, "Screen") : (.heard, "Mic")
        }
        return song.flatMap { songSources[$0.stableKey] }
    }
    var translationEngine: TranslationEngine? { song.flatMap { songEngines[$0.stableKey] } }
    var skippedEngines: [TranslationEngine: String] { translator.skipped }
    /// Credit for the words on screen: "Lyrics from LRCLIB", or "Transcribed by Undersong"
    /// when they were written down from the singing.
    var lyricsCredit: String? {
        if quranFollow != nil { return settings.quranFont.isIndoPak ? "Quran · IndoPak mushaf" : "Quran · Madinah mushaf" }
        if phase == .transcribing {
            if SessionClock.now - lastPlayerCaptionAt < 30 { return isCaptions || song == nil ? "Captions from YouTube" : "Lyrics from YouTube's captions" }
            return SessionClock.now - lastScreenCaptionAt < 30 ? "Lyrics from the video's captions" : "Transcribed by \(AppBrand.name)"
        }
        guard let lyrics else { return nil }
        switch lyrics.source {
        case .audio: return "Transcribed by \(AppBrand.name)"
        case .captions: return "Lyrics from the video's captions"
        case .user: return "Your lyrics"
        case .community:
            let name = lyricsSource?.name.lowercased() ?? ""
            if name.contains("lyrics.ovh") { return "Lyrics from lyrics.ovh" }
            if name.contains("description") { return "Lyrics from the video's description" }
            // LRCLIB is where community lyrics come from, saved copies included.
            return "Lyrics from LRCLIB"
        }
    }

    /// Credit for the video the song is playing in: its channel (a remix's producer, the
    /// label), when screen reading saw it under this video's title.
    var videoCredit: String? {
        guard let channel = screenChannel, let title = lastScreenTitle, channel.title == nil || channel.title == title else { return nil }
        let name = channel.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return "Video by \(name) on YouTube"
    }

    /// A few characters for the floating window, e.g. "Synced · Apple".
    /// Live captions: what's spoken and what it's translated into ("Urdu → English"), in
    /// place of an artist.
    var captionsLanguages: String? {
        guard isCaptions, song?.artist == "Live captions" else { return nil }
        let spoken = spokenLanguage ?? songLanguage ?? settings.listeningLanguages.first
        return [spoken?.displayName, settings.targetLanguage.displayName].compactMap { $0 }.joined(separator: " → ")
    }

    var sourceChip: String? {
        guard let lyricsSource else { return nil }
        return [lyricsSource.kind.short, translationEngine?.short].compactMap { $0 }.joined(separator: " · ")
    }

    /// The song on screen has no position yet: nothing has placed it (a song found from its
    /// title starts like this), or the words never lined up.
    private var songUnplaced: Bool {
        guard let tracker = medley.activeTracker else { return true }
        // Plain (untimed) lyrics never get a clock: the words place them line by line.
        return tracker.status == .searching || (tracker.lyrics.isSynced && tracker.lyricTime(atClock: SessionClock.now) == nil)
    }

    /// Whether the lyrics on screen are known to be this recording's.
    enum LyricsCheck: String { case matched, checking, unconfirmed }
    /// Where Undersong thinks the video (or song) is, "2:04 / 5:33", to compare with the player.
    private(set) var shownTime: String?
    private(set) var lyricsCheck: LyricsCheck?
    private var lyricsMatchedAt: TimeInterval = -.infinity
    /// When the video's captions last were lines of the lyrics shown.
    private var captionsFitLyricsAt: TimeInterval = -.infinity
    private var lastMatchCheck: TimeInterval = 0

    private var loggedRate: Double = 1

    private func updateReadout(at now: TimeInterval) {
        if let rate = medley.activeTracker?.rate, abs(rate - loggedRate) > 0.005 {
            print("[Undersong] tempo: \(String(format: "%.2f", loggedRate)) → \(String(format: "%.2f", rate))×")
            loggedRate = rate
        }
        guard phase == .following, let song, let tracker = medley.activeTracker else {
            if shownTime != nil { shownTime = nil }
            if lyricsCheck != nil { lyricsCheck = nil }
            return
        }
        // The sung words fitting the lyrics, or recognition naming this song, confirm them.
        if now - lastMatchCheck > 5 {
            lastMatchCheck = now
            if singingMatchesCurrentSong() { lyricsMatchedAt = now }
        }
        let check: LyricsCheck
        if now - lastCurrentMatchAt < 90 || now - lyricsMatchedAt < 60 {
            check = .matched
        } else if pendingVerification != nil || songUnplaced || now - (shownSince ?? now) < 30 {
            check = .checking
        } else {
            check = .unconfirmed
        }
        if check != lyricsCheck { lyricsCheck = check }
        if check == .matched, now - lastMemorySave > 20 {
            // Confirmed as this song: make sure the copy is this video's cut before it's remembered.
            Task { [weak self] in await self?.recheckCopyLength() }
            rememberWhatWorks(at: now)
        }

        var time: String?
        let playAt = heldAt ?? now
        if !songUnplaced {
            func clock(_ t: TimeInterval) -> String {
                let s = max(0, Int(t))
                return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
            }
            if let range = playerOffset, playerOffsetSong == song.stableKey, now - lastCurrentMatchAt > 30 {
                // Following the video's own clock.
                let total = playerDuration.flatMap { $0.title == lastScreenTitle ? $0.length : nil }
                time = clock((range.lowerBound + range.upperBound) / 2 + playAt) + (total.map { " / " + clock($0) } ?? "")
            } else if !isRemixVideo, let t = tracker.lyricTime(atClock: playAt) {
                // The song's own timeline (recognition or the words). Not a remix's: its
                // video runs to its own time, not the original song's.
                let t = t - medley.versionOffset(songKey: song.stableKey)
                time = clock(t) + (song.duration.map { " / " + clock($0) } ?? "")
            }
        }
        if let shown = time, playbackStop == .paused { time = "⏸ " + shown }
        if time != shownTime { shownTime = time }
    }

    // MARK: Memory

    /// The lyrics are confirmed for this song (recognition or the sung words agree) and
    /// placed: remember which song and copy it is and how its timing lines up, for this
    /// video and this song, so the next play needs none of the work.
    /// The song the sung words alone named, and when: not remembered until confirmed later.
    private var wordsNamed: (key: String, at: TimeInterval)?

    private func rememberWhatWorks(at now: TimeInterval) {
        // Only timed lyrics, placed: a plain copy has no timing to share.
        guard let song, let lyrics, lyrics.isSynced, !mashupMode, !medley.isMashup, !songUnplaced, lyrics.source == .community else { return }
        // Named only from its words: the words that named it can't also confirm it. Wait for
        // the singing to keep matching a while later (a misheard phrase named "Arigatou").
        if let named = wordsNamed, named.key == song.stableKey, !(lyricsMatchedAt > named.at + 20) { return }
        lastMemorySave = now
        let offset = medley.versionOffset(songKey: song.stableKey)
        var entry = SongMemory(identity: song, recordID: lyrics.recordID, versionOffset: offset, videoLength: nil, savedAt: .now)
        memory.remember(entry, for: SongMemoryStore.songKey(song), shared: settings.shareWhatWorks)
        // The video on screen, when its title names this song.
        guard isScreenReading, let title = lastScreenTitle, let key = SongMemoryStore.videoKey(title) else { return }
        let name = TextNormalizer.normalize(LRCLIBClient.cleanTitle(song.title))
        guard name.count >= 3, TextNormalizer.normalize(title).contains(name) else { return }
        entry.videoLength = playerDuration.flatMap { $0.title == title ? $0.length : nil }
        // This upload's speed, once the singing has shown it (a slowed upload): the next
        // play starts at it instead of learning it again.
        if let tracker = medley.activeTracker, tracker.songClock.readings.count >= 4, abs(tracker.rate - 1) > 0.03 {
            entry.rate = (tracker.rate * 1000).rounded() / 1000
        }
        memory.remember(entry, for: key, shared: settings.shareWhatWorks)
    }

    /// A video whose song and lyrics were confirmed before (here or by other listeners):
    /// show them straight away. False when nothing is remembered or the lyrics can't load.
    private func recallVideo(_ title: String) async -> Bool {
        guard let key = SongMemoryStore.videoKey(title),
              let m = await memory.recall(key, shared: settings.shareWhatWorks),
              lastScreenTitle == title, song?.stableKey != m.identity.stableKey else { return false }
        // The title on screen comes first: a remembered song it doesn't name (a wrong pick
        // confirmed by someone before) is forgotten, not shown.
        let named = MediaTitleParser.parse(title).candidates.prefix(3)
        if !named.isEmpty, !MediaTitleParser.parse(title).isMashup, named.allSatisfy({ conflictsWithTitle(m.identity, title: $0) }) {
            print("[Undersong] memory: \(title) was remembered as \(m.identity.title), which the title doesn't name: forgetting it")
            memory.forget(key)
            return false
        }
        let saved = savedSong(for: m.identity)
        var lyrics = saved.flatMap { savedLyrics($0) }
        if lyrics?.recordID != m.recordID || lyrics?.lines.isEmpty != false, let id = m.recordID {
            lyrics = (await communityRecord(id)) ?? lyrics
        }
        // Copies remembered before only timed lyrics were saved may be plain text.
        guard let lyrics, !lyrics.lines.isEmpty, lyrics.isSynced, lastScreenTitle == title else { return false }
        // A snippet (a 96 s cover of the hook) can't follow a whole video: look it up afresh.
        if let length = m.videoLength, let copy = lyrics.duration, copy < length * 0.75 {
            print("[Undersong] memory: the copy remembered for \(title) is \(Int(copy)) s, the video \(Int(length)) s: looking again")
            memory.forget(key)
            return false
        }
        print("[Undersong] memory: \(title) is \(m.identity.title), as confirmed before")
        let now = SessionClock.now
        medley = MedleyTracker()
        songLyrics = [:]
        songIdentities = [:]
        song = m.identity
        songIdentities[m.identity.stableKey] = m.identity
        songStartedAt = now
        titleSong = (m.identity, now)
        tentativeSong = nil
        pendingVerification = nil
        verifiedGroups.insert(Self.songGroup(m.identity))
        if let length = m.videoLength { playerDuration = (length, title) }
        rememberedRate = m.rate.map { ($0, title) }
        // A remix remembered with its own copy ("Haare Haare" by Nuh Beats): follow the video's clock.
        versionLyricsFor = nil
        if MediaTitleParser.versionLabel(title).map(MediaTitleParser.isRearranged) == true {
            let artist = lyrics.recordArtist.map(TextNormalizer.normalize) ?? ""
            let named = artist.count >= 3 && TextNormalizer.normalize(title).contains(artist)
            let sameLength = lyrics.duration.flatMap { d in m.videoLength.map { abs(d - $0) <= 4 } } ?? false
            if named || sameLength {
                versionLyricsFor = title
                print("[Undersong] memory: these are this version's own lyrics (\(lyrics.recordArtist ?? "same length")): following the video's clock")
            }
        }
        let translated = saved.map { Self.isTranslated(lyrics, saved: $0, target: settings.targetLanguage) && $0.lyrics?.recordID == lyrics.recordID } ?? false
        await gate(m.identity) { [weak self] in
            await self?.present(lyrics, for: m.identity, alreadyTranslated: translated, sourceName: "LRCLIB (remembered)")
        }
        return true
    }

    // MARK: Next video

    /// A different video, not the same title read differently (cut short, wrapped, a
    /// misread letter), and not one that names the song already showing.
    private func isNextVideo(_ title: String, after previous: String) -> Bool {
        guard phase == .following || phase == .transcribing || playbackStop == .ended, Self.looksLikeSongTitle(title) else { return false }
        let a = TextNormalizer.normalize(title), b = TextNormalizer.normalize(previous)
        guard !a.isEmpty, !b.isEmpty, !a.hasPrefix(b), !b.hasPrefix(a), TextNormalizer.similarity(a, b) < 0.6 else { return false }
        if let song {
            let name = TextNormalizer.normalize(LRCLIBClient.cleanTitle(song.title))
            if name.count >= 3, a.contains(name) { return false }
        }
        return true
    }

    /// Starts afresh on the next video, keeping listening (and any call pause) going.
    private func moveToNextVideo(_ title: String) {
        print("[Undersong] next video: \(title) (was \(song?.title ?? "nothing"))")
        offerRating()
        let pause = micPause
        reset()
        micPause = pause
        lastScreenTitle = title
        songBoundaryAt = SessionClock.now
        phase = .listening
        lastLineIndex = nil
        pip.render(session: self, settings: settings)
    }

    // MARK: Pause and end

    enum PlaybackStop { case paused, ended }
    /// The music or video stopped: the lyrics stop with it. A pause carries on from the
    /// same spot when the sound comes back; an end waits for the next song.
    private(set) var playbackStop: PlaybackStop?
    /// The moment playback stopped: the lyrics are shown as they were then.
    private var heldAt: TimeInterval?
    /// When the pause was noticed: only a match after it says the song plays again. (A
    /// match from the last of the sound, handled after the quiet began, flipped the pause
    /// on and off every tick: 20 times in 3 s after a test song ended.)
    private var pausedAt: TimeInterval = 0

    /// When the sound went quiet, if it's quiet now. The phone's own sound goes silent
    /// the moment a video is paused; the mic only hears it as a clear drop in level.
    private func silenceStart(at now: TimeInterval) -> TimeInterval? {
        // The app's own player says when it's paused; nothing else is heard.
        if embeddedVideo != nil { return embeddedPausedAt }
        // A mid-roll ad pauses the video: the song carries on after it.
        if adShowing { return adStartedAt }
        // The progress bar is still moving: a quiet passage (a soft intro, a breath between
        // lines of a vocals-only or slowed upload), not a pause.
        if let moved = barAdvancedAt, now - moved.clock < max(3, moved.slack * 2 + 1.5) { return nil }
        let lastSound = appAudio.lastSoundAt
        // Recognition still placing the song after the phone went quiet: it's playing
        // somewhere the mic hears (another speaker), so go by the mic's level instead.
        if isScreenReading, lastSound > 0, now - lastSound < 600, lastCurrentMatchAt < lastSound + 3 {
            // Vocals-only versions go silent between lines.
            return now - lastSound > (isVocalsOnly ? 12 : 1.5) ? lastSound : nil
        }
        guard let since = boundaryQuietSince, now - since > (isVocalsOnly ? 12 : 2.5) else { return nil }
        return since
    }

    /// The song's position is past the end of the video it's from (its own clock), or of
    /// the recording while the sound has stopped.
    private func playedToEnd(at now: TimeInterval, quiet: Bool) -> Bool {
        guard let song, let tracker = medley.activeTracker, !songUnplaced else { return false }
        if let range = playerOffset, playerOffsetSong == song.stableKey,
           let total = playerDuration.flatMap({ $0.title == lastScreenTitle ? $0.length : nil }),
           range.lowerBound + now > total + 0.5 {
            return true
        }
        // A recording's listed length can differ from the video's: only with the sound gone.
        guard quiet, !isRemixVideo, let total = song.duration, let t = tracker.lyricTime(atClock: now) else { return false }
        return t - medley.versionOffset(songKey: song.stableKey) > total - 3
    }
    /// The song that ended and where its lyrics were then.
    private var ended: (key: String, lyricTime: TimeInterval)?

    private func markEnded(at now: TimeInterval) {
        offerRating()
        playbackStop = .ended
        ended = song.flatMap { s in medley.activeTracker?.lyricTime(atClock: now).map { (key: s.stableKey, lyricTime: $0) } }
        print("[Undersong] the song played to its end: lyrics stopped")
    }

    /// A remix plays its own beat for a while (no singing) where the original goes on
    /// singing: hold the lyrics where the voice stopped, and carry on from there when the
    /// singing comes back, instead of running ahead on the original's clock.
    private func updateRemixVoiceBreak(at now: TimeInterval) {
        // A mapped video knows its own beats (see `VideoMap`): no guessing from silence.
        guard phase == .following, isRemixVideo, !mashupMode, playbackStop == nil, singing.isWanted,
              let song, medley.activeKey == song.stableKey, !songUnplaced, placedListenMap == nil, embeddedMap == nil else {
            if remixVoiceBreakAt != nil {
                remixVoiceBreakAt = nil
                remixHeldFrom = nil
                if playbackStop == nil { heldAt = nil }
            }
            return
        }
        if let since = remixVoiceBreakAt {
            guard lastVoiceWordAt > since else { return }
            let back = cloudWords.first { $0.time > since }?.time ?? lastVoiceWordAt
            // Held from where the card was, not from the last word: only that time is made up.
            medley.hold(for: max(0, back - (remixHeldFrom ?? since)))
            remixVoiceBreakAt = nil
            remixHeldFrom = nil
            heldAt = nil
            // The remix may have cut ahead during its beat: the next clear words decide.
            placementUnsure = true
            print("[Undersong] remix: the singing is back after \(String(format: "%.1f", back - since)) s of beat: lyrics carry on from where it stopped")
            return
        }
        // Online clips come every ~5 s, a second or two after their sound: 8 s with no word
        // means a whole clip with no singing at all.
        // While the mic has its turn the phone's sound isn't transcribed: no words then
        // (and for a clip after) says nothing about the singing.
        guard now - micTrialUntil > 10,
              lastVoiceWordAt > 0, now - lastVoiceWordAt > 8, now - lastVoiceWordAt < 60,
              let line = currentLine, !line.text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        // Held where the card is now: going back to the last word heard would flip the card
        // back a line or two, and the words online come in clips, so a gap is often late words.
        let since = lastVoiceWordAt + 1.5
        remixVoiceBreakAt = since
        remixHeldFrom = now
        heldAt = now
        print("[Undersong] remix: no singing for \(Int(now - lastVoiceWordAt)) s where the lyrics sing: holding them (the remix's own beat)")
    }

    private func updatePlayback(at now: TimeInterval) {
        guard phase == .following, medley.activeTracker != nil else {
            if playbackStop != nil { playbackStop = nil; heldAt = nil; ended = nil }
            return
        }
        let quiet = silenceStart(at: now)
        switch playbackStop {
        case nil:
            if playedToEnd(at: now, quiet: quiet != nil) {
                heldAt = quiet ?? now
                markEnded(at: now)
            } else if let quiet {
                playbackStop = .paused
                heldAt = quiet
                pausedAt = now
                print("[Undersong] the music stopped \(String(format: "%.1f", now - quiet)) s ago: lyrics paused there")
            }
        case .paused:
            // Paused at the very end: the video finished.
            if playedToEnd(at: now, quiet: quiet != nil) { markEnded(at: now); return }
            // Recognition placing the song again means it's playing (heard by the mic,
            // if the phone itself went quiet).
            let placedSince = heldAt != nil && lastCurrentMatchAt > pausedAt
            guard quiet == nil || placedSince, let since = heldAt else { return }
            // Carry on from the same spot: the song didn't move while it was paused. A
            // fresh match already says where it is.
            let held = now - since
            if !placedSince {
                medley.hold(for: held)
                if let range = playerOffset { playerOffset = (range.lowerBound - held)...(range.upperBound - held) }
            }
            playbackStop = nil
            heldAt = nil
            print("[Undersong] the music is back after \(String(format: "%.1f", held)) s: lyrics carry on")
        case .ended:
            // Another song, or this one started again (a replay, a seek back: recognition
            // or the video's time moved it back inside the song).
            let t = medley.activeTracker?.lyricTime(atClock: now)
            if song?.stableKey != ended?.key || (t.map { $0 < (ended?.lyricTime ?? 0) - 5 } ?? false) {
                playbackStop = nil
                heldAt = nil
                ended = nil
                print("[Undersong] a song is playing again: lyrics carry on")
            }
        }
    }

    var isMusicBreak: Bool { phase == .following && position?.isBreak == true }
    /// Seconds until singing starts again, during a break.
    var breakCountdown: TimeInterval? { isMusicBreak ? position?.upcomingIn : nil }
    /// How long the current break is (from when it was first seen), so its dots fill across it.
    var breakLength: TimeInterval? {
        guard isMusicBreak, let b = currentBreak, b.next == position?.upcomingLineIndex else { return nil }
        return b.length
    }
    private var currentBreak: (next: Int?, length: TimeInterval)?
    private var lastVoiceBreakLog: TimeInterval = 0

    /// Singing (or a voice) heard in the last few seconds, online or by the phone.
    private func voiceHeardRecently(at now: TimeInterval) -> Bool {
        if Self.distinctWords(cloudWords.filter { $0.time >= now - 10 }) >= 2 { return true }
        return Self.distinctWords(transcriber.window(seconds: 5)) >= 2
    }

    /// What Undersong is doing, in a few plain words, until the lyrics are flowing.
    var statusLine: String? {
        guard isActive else { return nil }
        if adShowing { return "Ad playing: waiting for the song" }
        if micPause == .onCall, !hearsPhoneSound {
            return song != nil ? "On a call: following the song without the mic" : "Paused for your call"
        }
        if micPause == .busy, !hearsPhoneSound { return "Waiting for the microphone…" }
        // The app's own player: the video's title and clock (and captions), no mic.
        if micRefused, lyrics?.lines.isEmpty != false { return "The microphone is off: waiting for the video's captions" }
        let source = embeddedVideo != nil || micRefused ? "Watching" : hearsPhoneSound ? "Hearing your \(Device.name)'s sound" : "Listening with the mic"
        switch phase {
        case .listening:
            // An early check rests on one match, which is often wrong: don't name it yet.
            if let p = pendingVerification { return p.early ? "\(source): checking a possible match…" : "Found \(p.identity.title)? Checking the words…" }
            if let tentativeSong { return "Found \(tentativeSong.title)? Checking the words…" }
            if mashupMode { return "Mashup: naming each song as it plays…" }
            if captionsTip { return Self.captionsTipText }
            if SessionClock.now - listeningSince > 20 { return "Can't name this one yet: listening for the words…" }
            return "\(source): recognising the song…"
        case .loadingLyrics:
            return "Loading the lyrics…"
        case .following:
            if playbackStop == .ended { return "Song ended" }
            if isRemixVideo, songUnplaced || isMusicBreak, let since = shownSince, SessionClock.now - since > 15 {
                return "Remix: if the lyrics drift, double-tap the line being sung in Full lyrics"
            }
            if playbackStop == .paused { return "Paused: the lyrics carry on with the music" }
            if pendingVerification != nil { return "Checking it's the right song…" }
            // The video's time ("1:23") places the song exactly, but YouTube hides it while
            // playing: ask for a tap once the song has waited a while.
            if isScreenReading, isTitleSongShown, songUnplaced, playerDuration?.title != lastScreenTitle,
               let since = shownSince, SessionClock.now - since > 12 {
                return "Tap the video once to show its time, so UnderSong can line up the lyrics"
            }
            if hasUntimedLyrics, position == nil {
                return "No timing for these lyrics: in Full lyrics, double-tap the line being sung"
            }
            if captionsTip { return Self.captionsTipText }
            return nil   // the lyrics (or the "finding your place" wave) say enough
        case .transcribing:
            if remixReturnKey != nil { return "Remix: showing what's sung where it differs from the original" }
            if captionsTip { return Self.captionsTipText }
            // Captions: the lines say it all.
            if isCaptions { return nil }
            return "No lyrics found: translating what it hears"
        default:
            return nil
        }
    }

    /// The listener tapped the line being sung right now (in the full lyrics): start the
    /// song's clock there. Recognition still refines it when it next hears the song.
    func placeAt(line index: Int) {
        guard phase == .following, let song, let lyrics, lyrics.lines.indices.contains(index) else { return }
        let now = SessionClock.now
        // The listener said where it is: show that at once, not after the steadiness wait.
        steadyShown = nil
        steadyPending = nil
        placementUnsure = false
        guard let start = lyrics.lines[index].start else {
            // Untimed lyrics: follow on from this line at singing pace.
            medley.placeUntimed(songKey: song.stableKey, line: index, atClock: now)
            playbackStop = nil
            heldAt = nil
            print("[Undersong] untimed lyrics: following on from line \(index) by a tap")
            return
        }
        let songTime = start - medley.versionOffset(songKey: song.stableKey) - syncNudge
        medley.seed(songKey: song.stableKey, songTime: songTime, atClock: now, source: .tap)
        playbackStop = nil
        heldAt = nil
        print("[Undersong] placed \(song.title) at line \(index) (\(String(format: "%.1f", start)) s) by a tap")
    }

    /// The lyrics found have no timing (LRCLIB only has plain text for this song): they can
    /// be read along in Full lyrics, and a double-tap there follows on from a line.
    var hasUntimedLyrics: Bool { phase == .following && lyrics.map { !$0.isSynced && !$0.lines.isEmpty } == true }

    /// The user's earlier/later adjustment for the song on screen.
    var syncNudge: TimeInterval { song.map { settings.syncNudge(for: $0.stableKey) } ?? 0 }
    func nudgeSync(by delta: TimeInterval) {
        guard let song else { return }
        score.nudges += 1
        let value = (settings.syncNudge(for: song.stableKey) + delta).clamped(to: -5...5)
        settings.setSyncNudge(abs(value) < 0.01 ? 0 : value, for: song.stableKey)
    }
    /// Script the lyrics are written in.
    var originalScript: Script { lyrics?.script ?? .latin }
    /// Script the lyrics are shown in (the user can show Hindi in Urdu letters, and so on).
    var script: Script { displayScript.script ?? originalScript }
    var displayScript: DisplayScript {
        let language = lyrics?.language
        let options = DisplayScript.options(for: originalScript, language: language)
        if settings.hasChosenDisplayScript(for: language) {
            let choice = settings.displayScript(for: language)
            // "Original" for Urdu means Urdu's own letters: lines heard as they're sung (and
            // some lyrics copies) come in Hindi letters, so they're shown in Urdu script.
            if choice == .original, language == .urdu, originalScript == .devanagari, options.contains(.urdu) { return .urdu }
            return options.contains(choice) ? choice : .original
        }
        // Nothing picked for this language yet. Hindi, Urdu and Punjabi share their words and
        // community lyrics are often in another one's letters (Pehli Waar in Devanagari):
        // use the script picked for a sibling language, else the listener's first language's.
        guard originalScript != .latin, language?.isHindustani ?? true else { return .original }
        for sibling in SongLanguage.allCases where sibling.isHindustani && sibling != language
            && settings.hasChosenDisplayScript(for: sibling) {
            let choice = settings.displayScript(for: sibling)
            if choice != .original, options.contains(choice) { return choice }
        }
        let first = settings.listeningLanguages.first
        if first == .urdu, originalScript != .nastaliq, options.contains(.urdu) { return .urdu }
        if first == .hindi, originalScript != .devanagari, options.contains(.devanagari) { return .devanagari }
        return .original
    }
    var scriptOptions: [DisplayScript] {
        lyrics?.lines.isEmpty == false ? DisplayScript.options(for: originalScript, language: lyrics?.language) : []
    }
    func setDisplayScript(_ choice: DisplayScript) {
        settings.setDisplayScript(choice, for: lyrics?.language)
    }

    /// A line as it should be shown, in the chosen script, with word timings kept.
    func display(_ line: LyricLine) -> LyricLine {
        let choice = displayScript
        guard choice != .original else { return line }
        let key = "\(choice.rawValue)|\(line.text)"
        var out: LyricLine
        if let cached = displayCache[key] {
            out = cached
        } else {
            out = ScriptConverter.convert(line, from: originalScript, language: lyrics?.language,
                                          to: choice, style: settings.romanizationStyle)
            if displayCache.count > 2000 { displayCache.removeAll() }
            displayCache[key] = out
        }
        out.id = line.id
        out.start = line.start
        out.translation = line.translation
        out.transliteration = line.transliteration
        out.note = line.note
        return out
    }
    @ObservationIgnored private var displayCache: [String: LyricLine] = [:]

    /// Mashups: which song of how many is playing now ("Song 2 of 3").
    var mashupPart: (index: Int, count: Int)? {
        guard medley.isMashup, let key = medley.activeKey, let i = medley.songKeys.firstIndex(of: key) else { return nil }
        return (i + 1, medley.songKeys.count)
    }
    var mashupTitles: [String] { medley.songKeys.compactMap { songIdentities[$0]?.title } }

    // MARK: Dependencies
    private let settings: UserSettings
    private let subscriptions: SubscriptionStore
    private let usage: UsageStore
    private let translator: TranslationCoordinator
    private let pip: LyricsPiPController
    private let liveActivity = LiveActivityManager()
    private var modelContext: ModelContext?

    private let audio = AudioListener()
    private let appAudio = AppAudioFeed()
    private let recognizer = SongRecognizer()
    private let transcriber = LiveTranscriber()
    /// What worked for each video and song (see `SongMemory`).
    private let memory = SongMemoryStore()
    private var lastMemorySave: TimeInterval = 0

    private let lyricsFinder: LyricsFinder = {
        var finder = LyricsFinder()
        // Community lyrics aren't licensed: App Store builds don't look them up.
        finder.isEnabled = SharedStore.communityLyricsAllowed
        finder.onAttempt = { source, hit in print("[Undersong] lyrics source \(source): \(hit ? "hit" : "miss")") }
        finder.onSearch = { query, top in print("[Undersong] words query \"\(query)\" → \(top.isEmpty ? "nothing" : top.joined(separator: "; "))") }
        return finder
    }()
    private let calls = CallMonitor()

    /// One lyrics tracker per song heard; a normal song is a medley of one.
    private var medley = MedleyTracker() {
        didSet {
            #if DEBUG
            // Test builds: what replaced the song's clock (a new tracker, another song).
            let before = oldValue.activeTracker?.songClock.readings.count ?? 0
            let after = medley.activeTracker?.songClock.readings.count ?? 0
            if oldValue.activeKey != medley.activeKey || (before > 0 && after == 0) {
                let callers = Thread.callStackSymbols.dropFirst(2).prefix(3).map { String($0.split(separator: " ").dropFirst(3).prefix(1).joined().prefix(90)) }
                print("[Undersong] medley: active \(oldValue.activeKey?.prefix(30) ?? "-") → \(medley.activeKey?.prefix(30) ?? "-"), readings \(before) → \(after), from \(callers.joined(separator: " < "))")
            }
            #endif
        }
    }
    private var songLyrics: [String: Lyrics] = [:]
    private var songIdentities: [String: SongIdentity] = [:]
    private var songStartedAt: TimeInterval?
    private var lastMicRetry: TimeInterval = 0
    private var lastAppleMusicSync: TimeInterval = 0
    private var loop: Task<Void, Never>?
    /// Keeps the floating window drawn while it's up and listening is stopped.
    private var idleLoop: Task<Void, Never>?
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
        // The floating window's play/pause button starts and stops listening, so the user
        // needn't come back to the app.
        pip.onPlayPause = { [weak self] playing in
            guard let self else { return }
            print("[Undersong] floating window: \(playing ? "listen" : "stop")")
            if playing { Task { await self.start(captions: self.settings.listenMode == .captions) } } else { self.stop(keepPiP: true) }
        }
        pip.onSkip = { [weak self] forward in
            guard let self else { return }
            if forward { self.settings.showKaraoke.toggle() } else { self.settings.showTranslation.toggle() }
            self.syncNote = forward ? "Karaoke \(self.settings.showKaraoke ? "on" : "off")" : "Translation \(self.settings.showTranslation ? "on" : "off")"
            print("[Undersong] floating window: \(self.syncNote ?? "")")
            self.pip.render(session: self, settings: self.settings)
        }
        calls.onChange = { [weak self] onCall in
            Task { @MainActor in self?.callChanged(onCall: onCall) }
        }
        shownTarget = settings.targetLanguage
        followTargetLanguage()
    }

    func attach(modelContext: ModelContext) { self.modelContext = modelContext }

    /// The language the translations shown are in, to notice another being chosen.
    @ObservationIgnored private var shownTarget: SongLanguage?

    /// Another language chosen to translate into, wherever it's chosen (the lyrics' own
    /// menu, Settings, Capiche's home screen): what's showing changes to it at once.
    private func followTargetLanguage() {
        withObservationTracking { _ = settings.targetLanguage } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.followTargetLanguage()
                guard self.settings.targetLanguage != self.shownTarget else { return }
                self.shownTarget = self.settings.targetLanguage
                self.targetLanguageChanged()
            }
        }
    }

    // MARK: - Control

    /// Captions: no song to find, no lyrics. What's said (a talk, a lecture, a video) is
    /// written out line by line as it's heard, translated and transliterated, on the card
    /// and in the floating window.
    private(set) var isCaptions = false

    /// `title`: what's playing, when it's known before anything is heard (a recitation
    /// Shazam named, a video picked in the app). `fromPlayer`: a video in the app's own
    /// player, whose captions are written out even without the mic.
    func start(captions: Bool = false, title: String? = nil, fromPlayer: Bool = false) async {
        guard !isActive else { return }
        reset()
        // Captions are named after what's playing now, not a video seen before (a title
        // on screen is read again within seconds).
        if captions || title != nil { lastScreenTitle = title }
        isCaptions = captions || (SimulatedPlay.isOn && SimulatedPlay.captions)
        recognizer.isOff = isCaptions
        // Listen offers to start screen reading when it isn't running: go by whether the
        // extension is really there, not by a flag a stopped broadcast left behind.
        isScreenReading = SharedStore.screenReadingAlive
        screenReadingStopped = SharedStore.defaults.bool(forKey: SharedStore.Key.screenReading) && !isScreenReading
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map { "\($0.portType.rawValue) (\($0.portName))" }
        print("[Undersong] sound plays through: \(outputs.joined(separator: ", "))")
        var keepsMicOff = false
        #if DEBUG
        // A muted test of the app's own player never uses the mic (see AudioListener): don't ask.
        keepsMicOff = AudioListener.roomOnly
        #endif
        let micAllowed = SimulatedPlay.isOn || embeddedVideo != nil || keepsMicOff ? true : await AudioListener.requestPermission()
        micRefused = false
        if !micAllowed {
            guard fromPlayer else {
                phase = .failed("\(AppBrand.name) needs the microphone to hear \(isCaptions ? "what's said" : "the music"). You can turn it on in Settings › \(AppBrand.name).")
                return
            }
            // The video's own captions come from the player, not the mic: write those out.
            micRefused = true
            print("[Undersong] the mic is off: only the video's own captions are written out")
        }
        // A simulated play on the Mac can't answer iOS's question: hear the words online only.
        if SimulatedPlay.isOn || embeddedVideo != nil || micRefused || keepsMicOff {
            print("[Undersong] \(embeddedVideo != nil || micRefused || keepsMicOff ? "the app's own player" : "simulated play"): speech recognition on the phone skipped")
        } else if !(await LiveTranscriber.requestPermission()) {
            // Without it the sung words can't be heard: mashups and lyrics-free songs suffer.
            print("[Undersong] speech recognition permission denied")
            syncNote = "Turn on Speech Recognition for \(AppBrand.name) in Settings so it can hear the words"
        }

        songLanguage = settings.listeningLanguages.first
        phase = .listening
        startLoop()

        // Always try the mic first: CallKit can list calls that don't hold the mic (a VoIP
        // app in the background), so it only decides the message when the mic is refused.
        // During a real phone or FaceTime call iOS keeps the mic for the call: wait calmly
        // and start listening the moment the call ends.
        do {
            // Right after the permission alerts the app may not be fully active yet, and
            // another recorder can briefly hold the mic ('!pri'), so retry a few times.
            var startError: Error?
            for attempt in 0..<4 {
                do {
                    try startMic()
                    startError = nil
                    break
                } catch {
                    startError = error
                    try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
                }
            }
            if let startError {
                print("[Undersong] mic start failed: \(startError) onCall=\(calls.isOnCall)")
                if (startError as? AudioListener.ListenError)?.isMicBusy == true {
                    micPause = calls.isOnCall ? .onCall : .busy
                } else {
                    stop()
                    phase = .failed(startError.localizedDescription)
                    return
                }
            }
        }

        if isCaptions {
            beginCaptions()
            return
        }
        // UnderSong recognises the Quran being recited too (see `followRecitation`).
        if embeddedVideo == nil { loadQuran() }
        // Apple Music knows the exact song and position, even with headphones or on a call.
        if !SimulatedPlay.isOn, embeddedVideo == nil, NowPlayingService.shouldAsk {
            _ = await NowPlayingService.requestPermission()
        }
        await syncWithAppleMusic()
    }

    private func beginCaptions() {
        captionsStartedAt = .now
        if settings.recogniseSingingOnline { singing.warmUp() }
        let stamp = Date.now.formatted(date: .omitted, time: .shortened)
        song = SongIdentity(title: lastScreenTitle ?? "Captions, \(stamp)", artist: "Live captions")
        captionsSong = song
        songLanguage = settings.listeningLanguages.first
        print("[Undersong] captions: writing out what's said\(songLanguage.map { " (\($0.rawValue))" } ?? "")")
        beginTranscribing()
        loadQuran()
    }

    /// The card's name while captions are written out (a recited surah has its own).
    private var captionsSong: SongIdentity?

    // MARK: - Quran

    /// A recitation being followed (see `RecitationFollow`).
    private typealias QuranFollow = RecitationFollow
    /// Where the mushaf marks a place to pause inside each ayah, by surah.
    private var quranStops: [Int: [[Int]]] = [:]

    private let quranLibrary = QuranLibrary()
    private var quranIndex: QuranIndex?
    private var quranLoading = false
    private var quranFollow: QuranFollow?
    /// Ayahs heard while following, in order: they join the transcript when it ends.
    private var quranHeard: [Int] = []
    /// The captions written out before the recitation began, to go back to.
    private var captionsBeforeQuran: Lyrics?
    private var lastQuranCheck: TimeInterval = 0
    /// Since when clear speech hasn't fit the surah being followed.
    private var quranMissSince: TimeInterval?
    /// The recitation last left, for two minutes: the same surah heard again from
    /// the next ayah or so means something was said between ayahs (a translation read
    /// after each, or a talk going through the surah).
    private var quranLeft: (surah: Int, ayah: Int, heardAt: TimeInterval, at: TimeInterval)?
    /// How long after leaving a surah its next ayahs bring it back.
    static let quranResumeWindow: TimeInterval = 120
    /// How long other speech lasted between ayahs of the surah followed, the last few times.
    private var quranInterludes: [TimeInterval] = []
    /// The ayah the card last showed, for a simulated play's log.
    private var loggedCardAyah = 0
    private var lastCardWaitLog: TimeInterval = 0
    private var loggedUnplacedAt: TimeInterval = 0
    /// The words of the followed surah's meaning in the language spoken around it, per ayah.
    private var quranMeaning: (surah: Int, words: [Set<String>])?
    private var loggedMeaningAt: TimeInterval = 0
    /// The ayah (and word) the Quran card last showed, the place heard then, and since when
    /// the card has shown that ayah.
    private var quranCardFloor: (surah: Int, ayah: Int, word: Int, heardAt: TimeInterval, since: TimeInterval)?
    /// Words recited lately, for two minutes: whole recited clips, and the ayah in a clip
    /// that also holds other speech (a translation read after each ayah).
    private var recitedWords: [HeardWord] = []
    /// When other speech was heard (a clip that isn't a recitation), for two minutes.
    private var otherSpeechAt: [TimeInterval] = []
    /// Ayahs heard one straight after the other, nothing else said between, while the card
    /// waits at each ayah's end (see `advance`).
    private var ayahsStraightOn = 0
    /// When a clip was last heard as a recitation.
    private var recitedAt: TimeInterval?
    /// How many recited words a simulated play's log last listed.
    private var loggedSpacedCount = -1
    @ObservationIgnored private var titledSurahs: (title: String, surahs: [Int])?
    /// The title of the recitation Shazam named last (kept across the switch to following it).
    @ObservationIgnored private var recognisedRecitationTitle: String?

    /// The surahs the playing video's title names ("Surah Mulk | Surat No 67"), worked out
    /// once per title.
    private var surahsInTitle: [Int] {
        guard let title = lastScreenTitle else { return [] }
        if let cached = titledSurahs, cached.title == title { return cached.surahs }
        // A recitation Shazam named: its title names the surah without the word surah
        // ("Al-Mulk"). Al-Mulk's 13th ayah's end was taken for Al Imran 119 for 6 s.
        let surahs = title == recognisedRecitationTitle ? SurahNames.namedInRecitation(title) : SurahNames.named(in: title)
        titledSurahs = (title, surahs)
        if !surahs.isEmpty { print("[Undersong] quran: the title names surah \(surahs.map(String.init).joined(separator: ", "))") }
        return surahs
    }

    /// A simulated play's log: words lined up a way off from the place, not taken.
    private func logUnplaced(_ r: AlignmentResult, from follow: RecitationFollow, why: String) {
        #if DEBUG
        guard SimulatedPlay.isOn else { return }
        print(String(format: "[Undersong] quran: not placed at %.1f s, from %d:%d: %d:%d, %d words, %d%%, %@",
                     SimulatedPlay.elapsed, follow.ayah, follow.word, r.lineIndex + 1, r.wordIndex, r.matchedWords, Int(r.confidence * 100), why))
        #endif
    }

    /// The place the words `found` was found from line up at as well, in the passage the
    /// words recited lately (or heard lately) point to, when that's elsewhere and more of
    /// them line up there. Not the surah just left: its words are still among them.
    private func alongRecitedLately(_ found: QuranIndex.Match, words: [HeardWord], spaced: [HeardWord], plain: [HeardWord],
                                    now: TimeInterval, in index: QuranIndex) -> QuranIndex.Match? {
        guard !words.isEmpty else { return nil }
        let wide = [spaced, plain].filter { Self.distinctWords($0) >= 6 }
            .compactMap { index.match($0, minimumWords: 6, minimumConfidence: 0.5) }
            .max { ($0.matchedWords, $0.confidence) < ($1.matchedWords, $1.confidence) }
        guard let wide, wide.matchedWords > found.matchedWords,
              wide.surah != found.surah || abs(wide.ayah - found.ayah) > 1 else { return nil }
        if let left = quranLeft, left.surah == wide.surah, now - left.at < Self.quranResumeWindow { return nil }
        guard let there = index.match(words, surah: wide.surah, around: wide.ayah, minimumWords: found.matchedWords,
                                      minimumConfidence: found.confidence - 0.05),
              there.ayah >= wide.ayah - 1, there.ayah <= wide.ayah + 2 else { return nil }
        return there
    }

    /// Where the words are recited, the surah the title names first: an ayah's words are
    /// often in other surahs too (Al-Mulk's "وهو على كل شيء قدير الذي خلق" lines up with
    /// Hud 7, 77%). Another surah only on a clear match (90%) of more of its words.
    private static func match(_ words: [HeardWord], minimum: Int, confidence: Double, titled: [Int], in index: QuranIndex) -> QuranIndex.Match? {
        let found = index.match(words, minimumWords: minimum, minimumConfidence: confidence)
        guard !titled.isEmpty else { return found }
        if let found, titled.contains(found.surah) { return found }
        let own = titled.compactMap { index.match(words, inSurah: $0, minimumWords: minimum, minimumConfidence: confidence) }
            .max { ($0.matchedWords, $0.confidence) < ($1.matchedWords, $1.confidence) }
        guard let found else { return own }
        if found.confidence >= 0.9, found.matchedWords > (own?.matchedWords ?? 0) { return found }
        return own
    }

    /// Captions in Capiche, which carries the Quran's text: get it ready to follow.
    private func loadQuran() {
        guard quranIndex == nil, !quranLoading, QuranLibrary.isAvailable else { return }
        quranLoading = true
        Task { [weak self, quranLibrary] in
            let index = await quranLibrary.matchIndex()
            let stops = await quranLibrary.waqfStops()
            self?.quranIndex = index
            self?.quranStops = stops
            self?.quranLoading = false
            // A clip heard in Urdu (or English) that's mostly the Quran's words: a
            // recitation, heard again as Arabic. Just after a recitation's opening, or
            // between its ayahs, one with some of them in it too: its next ayah, with a
            // translation of it in the same clip.
            if let index {
                self?.singing.looksQuranic = { text, nearby in
                    let words = [HeardWord(text: text, time: 0)]
                    let count = QuranIndex.fold(text).split(separator: " ").count
                    let share = index.quranicShare(words)
                    return count >= 3 && share >= 0.65 || nearby && count >= 2 && share >= 0.3
                }
                // Heard again as Arabic, it's shown when it's an ayah (or the opening) all
                // through. Speech that isn't, heard as Arabic, can come out as an Arabic
                // sentence of words that are all in the Quran.
                self?.singing.isRecitation = { text in
                    let words = text.split(separator: " ").enumerated().map { HeardWord(text: String($0.element), time: Double($0.offset) * 0.4) }
                    guard words.count >= 3, index.quranicShare(words) >= 0.65 else { return false }
                    return QuranIndex.withoutOpenings(words).count <= words.count - 3
                        || index.match(words, minimumWords: 3, minimumConfidence: 0.6) != nil
                }
            }
        }
    }

    /// Every couple of seconds in captions: is the Quran being recited, and where? A
    /// recitation (or a long quotation in a talk) shows its surah ayah by ayah, in the
    /// mushaf's own script with a trusted translation; the captions come back when it ends.
    /// UnderSong: when listening for songs turned into following a recitation (the clock).
    private var recitationFromMusic: TimeInterval?
    private var switchingMode = false

    /// UnderSong hears the Quran being recited: it follows it as Capiche does, surah and
    /// ayah with the translation, instead of looking for a song.
    /// `startsAt`: the surah whose first ayah began then (the basmala heard, then Shazam named it).
    private func followRecitation(because why: String, title: String? = nil, carrying heard: [HeardWord] = [],
                                  startsAt: (surah: Int, at: TimeInterval)? = nil) {
        guard !isCaptions, isActive, QuranLibrary.isAvailable, !switchingMode else { return }
        print("[Undersong] recitation heard (\(why)): following the Quran")
        switchMode(captions: true, title: title, carrying: heard, startsAt: startsAt)
    }

    /// The recitation last followed, when it was left: its reciter's pace and pauses carry
    /// on to the next surah found (see `RecitationFollow.carryReciter`).
    private var reciterLeft: (follow: QuranFollow, at: TimeInterval)?

    /// UnderSong's clips heard as Arabic lately, while no song is named (see `heardLanguage`).
    /// `span`: when its words were said, where the clip's times came with it.
    private var arabicHeard: [(text: String, at: TimeInterval, asked: Bool, span: (from: TimeInterval, to: TimeInterval)?)] = []
    /// UnderSong, no song named: when a clip heard as Arabic last held the Quran's words.
    private var quranWordsHeardAt: TimeInterval?
    /// UnderSong, no song named: when the basmala heard last ended, and when it was heard.
    private var basmalaHeard: (end: TimeInterval, at: TimeInterval)?

    /// `heard`: recited words heard before the switch, to place the recitation with at once.
    private func switchMode(captions: Bool, title: String?, carrying heard: [HeardWord] = [],
                            startsAt: (surah: Int, at: TimeInterval)? = nil) {
        switchingMode = true
        let switchedAt = SessionClock.now
        Task { [weak self] in
            guard let self else { return }
            self.stop(keepPiP: true)
            self.singing.letGoClipsInFlight()
            await self.start(captions: captions, title: title)
            self.recitationFromMusic = captions ? SessionClock.now : nil
            self.switchingMode = false
            // The reciter went on while listening restarted.
            if captions { self.singing.countAsVoice(since: switchedAt) }
            if captions, !heard.isEmpty, self.isActive {
                self.noteRecited(heard)
                self.lastQuranCheck = 0
            }
            // The card from the surah's first ayah at once (Al-Fatiha's second: its first is the
            // basmala), placed from the words heard next. Al-Mulk, named by Shazam 7 s into its
            // first ayah, was shown from its second, 22 s later.
            if captions, let begin = startsAt, self.isActive, self.quranFollow == nil {
                let now = SessionClock.now
                // Where the basmala ended by the voice: the pause after it. Its end as heard
                // can be early (Scribe wrote the whole basmala from a clip that ended in its
                // last word, 2.5 s of voice before it ended), and the time since then, taken for
                // al-Mulk's 1st ayah, put its 2nd on the card 4.1 s early.
                let back = self.singing.voiceBack(afterPauseFrom: begin.at - 1)
                print(String(format: "[Undersong] quran: the basmala heard, then the recitation named: surah %d from its start%@", begin.surah,
                             back.map { String(format: " (the voice paused after the basmala, %+.1f s from its end as heard)", $0 - begin.at) } ?? ""))
                let first = begin.surah == 1 ? 2 : 1
                self.showQuran(QuranIndex.Match(surah: begin.surah, ayah: first, confidence: 1, matchedWords: 0, firstAyah: first,
                                                word: 0, heardAt: min(back ?? begin.at, now)), at: now)
            }
        }
    }

    /// A clip heard as Arabic that's an ayah (six of its words in order, or the opening
    /// and more): a nasheed's "لا إله إلا الله" is the Quran's words, but not a recitation.
    static func isRecited(_ text: String, in index: QuranIndex) -> Bool {
        let words = text.split(separator: " ").enumerated().map { HeardWord(text: String($0.element), time: Double($0.offset) * 0.4) }
        guard words.count >= 5, index.quranicShare(words) >= 0.65 else { return false }
        let opening = QuranIndex.withoutOpenings(words).count <= words.count - 4
        return index.match(words, minimumWords: opening ? 3 : 6, minimumConfidence: 0.75) != nil
    }

    private func followQuran(at now: TimeInterval) {
        guard let index = quranIndex else { return }
        singing.recitationNearby = quranFollow != nil || quranLeft.map { now - $0.at < Self.quranResumeWindow } == true
            || openingHeardAt.map { now - $0 < 180 } == true || recitedAt.map { now - $0 < 90 } == true
        // UnderSong just turned to following a recitation it heard, no card yet: as if its
        // opening was just heard (al-Mulk's second ayah went in one 8.4 s clip).
        let justTurned = quranFollow == nil && recitationFromMusic.map { now - $0 < 30 } == true
        singing.recitationLikely = quranFollow == nil
            && (openingHeardAt.map { now - $0 < 20 } == true || recitedAt.map { now - $0 < 20 } == true || justTurned)
        // Short clips as a recitation starts, and as the next surah may: a basmala heard while
        // following one, or its last ayah reached (al-Ikhlas's first words came back 8 s after
        // they were recited, in a 7 s clip, and its first two ayahs never showed).
        // (Not with a translation read after each ayah: its words are heard better whole.)
        let lastAyah = quranFollow.map { !$0.waitsBetweenAyahs && $0.ayah >= $0.wordCounts.count && now - $0.heardAt < 60 } == true
        singing.recitationStarting = (quranFollow == nil && (openingHeardAt.map { now - $0 < 20 } == true || justTurned))
            || (quranFollow != nil && (nextOpeningHeardAt.map { now - $0 < 15 } == true || lastAyah))
        // Waiting through a translation for the next ayah: heard as Urdu, a clip with it in
        // can drop it (Al-A'la's 8th and 9th), so the clips are heard as Arabic too.
        singing.expectsAyah = quranFollow?.waitsBetweenAyahs == true
        // Whisper hears Arabic well; without it, the phone's own recogniser.
        let cloud = cloudWords.filter { $0.time >= now - 20 }
        let heard = cloud.isEmpty ? transcriber.window(seconds: 20) : cloud
        guard var follow = quranFollow else {
            guard phase == .transcribing else { return }
            // The surah just left, its next ayahs heard among other speech (a translation
            // read after each ayah): back to it.
            if let left = quranLeft, now - left.at < Self.quranResumeWindow {
                // The ayahs heard since on their own, then the newest words first, so the
                // speech before them doesn't dilute the ayah.
                var tries = [recitedWords.filter { $0.time > left.heardAt + 1 && $0.time >= now - 30 }]
                if let end = cloudWords.last?.time {
                    tries += [5.0, 9, 14].map { span in cloudWords.filter { $0.time > left.heardAt + 1 && $0.time >= end - span } }
                }
                for since in tries where !since.isEmpty {
                    if let m = index.match(since, surah: left.surah, around: left.ayah), m.ayah > left.ayah {
                        showQuran(m, at: now)
                        return
                    }
                }
                // Two words of the next ayah or the one after, recited just as written
                // ("فجعله غثاء"): a short ayah half heard.
                if let m = index.match(tries[0], surah: left.surah, around: left.ayah, minimumWords: 2, minimumConfidence: 0.9),
                   m.ayah > left.ayah, m.ayah <= left.ayah + 2 {
                    showQuran(m, at: now)
                    return
                }
            }
            // The last 10 s first, when nearly all of it is one passage: the recitation shows
            // as soon as a few words of it are in. Then the last 20 s, more loosely.
            // Only when most of what's heard is words of the Quran: lining words up is
            // costly, and a talk in Urdu or English isn't a recitation.
            // Without the blessings said after names and the closing said after a recitation
            // ("الحمد لله رب العالمين"): said in a talk, they aren't the Quran being recited.
            let plain = QuranIndex.withoutHonorifics(heard)
            let last = plain.filter { $0.time >= now - 10 }
            // A slow recitation (a few words, then a long pause): the last minute, when
            // nearly all of it is the Quran's words.
            let minute = cloud.isEmpty ? [] : QuranIndex.withoutHonorifics(cloudWords.filter { $0.time >= now - 60 })
            // A recitation with other speech after each ayah (a translation read out), its
            // ayahs short: the words recited over the last minute and a half, on their own.
            // A gap of over 40 s is a talk going on: only the words since it.
            let spaced = Self.sinceLastGap(recitedWords.filter { $0.time >= now - 90 }, gap: 40)
            var windows: [(words: [HeardWord], minimum: Int, confidence: Double)] = []
            if Self.distinctWords(last) >= 4, index.quranicShare(last) >= 0.6 { windows.append((last, 4, 0.7)) }
            if Self.distinctWords(plain) >= 5, index.quranicShare(plain) >= 0.5 { windows.append((plain, 5, 0.55)) }
            if Self.distinctWords(minute) >= 5, index.quranicShare(minute) >= 0.6 { windows.append((minute, 4, 0.6)) }
            if Self.distinctWords(spaced) >= 5 { windows.append((spaced, 5, 0.6)) }
            // The words recited since the last long gap, on their own: a talk that quotes an
            // ayah again isn't read together with words heard a minute before ("رضی اللہ عنہم").
            let burst = Self.sinceLastGap(spaced, gap: 8)
            if burst.count < spaced.count, Self.distinctWords(burst) >= 4 { windows.append((burst, 4, 0.8)) }
            // One short ayah recited on its own ("والذي قدر فهدى"): three words, all of them
            // lined up, with two found together in only a few places in the Quran. Also after
            // the opening (whose words don't count towards the five).
            if Self.distinctWords(spaced) >= 3, index.hasRarePair(spaced) { windows.append((spaced, 3, 0.9)) }
            if SimulatedPlay.isOn, spaced.count != loggedSpacedCount {
                loggedSpacedCount = spaced.count
                let offset = SimulatedPlay.elapsed - SessionClock.now
                let best = Self.distinctWords(spaced) >= 3 ? index.match(spaced, minimumWords: 1, minimumConfidence: 0) : nil
                print(String(format: "[Undersong] quran: recited lately at %.1f s: ", SimulatedPlay.elapsed)
                      + spaced.map { "\($0.text) (\(Int($0.time + offset)))" }.joined(separator: " ")
                      + (best.map { " → best \($0.surah):\($0.ayah), \($0.matchedWords) words, \(Int($0.confidence * 100))%" } ?? ""))
            }
            var found: QuranIndex.Match?
            var foundIn: [HeardWord] = []
            // Just after a basmala: the words since it as a surah's start, from three of them
            // (Al-Mulk's "تبارك الذي بيده" placed nothing until four or more were heard, a clip
            // later). Only one surah's start, and not one the title rules out.
            for words in [heard, spaced] where found == nil {
                guard let end = Self.openingEnd(in: words.filter { $0.time >= now - 20 }) else { continue }
                // Not the praise a talk opens with after it ("الحمد لله رب العالمين"), as Al-Fatiha's 2nd,
                // but where UnderSong turned to a recitation: its 2nd, a misheard word or two
                // after the basmala at most.
                let since = QuranIndex.withoutHonorifics(words.filter { $0.time > end + 0.05 },
                                                         keepingPraiseWithin: praiseMayBeFatiha ? 3 : 0)
                guard Self.distinctWords(since) >= 3,
                      let m = index.matchOpening(since, minimumWords: 3, minimumConfidence: 0.75, unique: true),
                      surahsInTitle.isEmpty || surahsInTitle.contains(m.surah),
                      m.heardAt.map({ now - $0 <= 30 }) ?? true else { continue }
                if quranLeft.map({ $0.surah == m.surah && now - $0.at < Self.quranResumeWindow }) == true { continue }
                found = m
                foundIn = since
                print("[Undersong] quran: after a basmala, the start of surah \(m.surah)")
            }
            let titled = windows.isEmpty ? [] : surahsInTitle
            for window in windows {
                guard var m = Self.match(window.words, minimum: window.minimum, confidence: window.confidence, titled: titled, in: index) else { continue }
                // The surah just left: picked up again only from words heard since (not the
                // ones it was followed by, still in the window), and near where it was left.
                // Ar-Rahman's ayahs are alike and its refrain comes 31 times.
                if let left = quranLeft, left.surah == m.surah, now - left.at < Self.quranResumeWindow {
                    let since = window.words.filter { $0.time > left.heardAt + 1 }
                    guard let near = index.match(since, surah: left.surah, around: left.ayah, minimumWords: 3, minimumConfidence: 0.5) else { continue }
                    // Further back than where it was left: only an ayah quoted again word for
                    // word (a talk going back over it), not a refrain said in many places.
                    if near.ayah < left.ayah {
                        guard near.matchedWords >= 4, near.confidence >= 0.9, index.isUnique(surah: near.surah, ayah: near.ayah) else { continue }
                    }
                    m = near
                }
                // Just after a surah was left, another one only on a clear match: the words of
                // the one left, and the closing said after it, line up loosely with many places
                // (Al-Asr's "الذين آمنوا وعملوا" and "الحمد لله رب العالمين" as Yunus 9–10, 68%).
                if let left = quranLeft, left.surah != m.surah, now - left.at < Self.quranResumeWindow, m.confidence < 0.8 { continue }
                // Where the reciter was half a minute ago isn't where they are now: an ayah
                // heard long before (still in the window), the ones since not heard clearly.
                if let at = m.heardAt, now - at > 30 { continue }
                // The first window that finds one, unless a later one lines its words up far
                // better (a re-quote matched exactly, over a loose match that took in words
                // said a minute before it).
                guard let first = found else {
                    found = m
                    foundIn = window.words
                    if m.confidence >= 0.9 { break }
                    continue
                }
                if m.matchedWords >= 4, m.confidence >= first.confidence + 0.2 { found = m; foundIn = window.words }
            }
            // A phrase found in many ayahs ("له ما في السماوات وما في الأرض"): where the words
            // recited lately put it, when it lines up as well there. Ayat al-Kursi's was taken
            // for An-Nisa 131 and shown for 3.4 s, with 16 words lately in Al-Baqarah 255.
            if let m = found, !titled.contains(m.surah),
               let there = alongRecitedLately(m, words: foundIn, spaced: spaced, plain: plain, now: now, in: index) {
                print("[Undersong] quran: \(m.surah):\(m.ayah) lines up as well at \(there.surah):\(there.ayah), where the words recited lately are: there")
                found = there
            }
            if let m = found {
                // Its ayahs heard so far with other speech between them: the card waits at
                // each ayah's end through it.
                let before = spaced.filter { $0.time <= (m.heardAt ?? now) + 0.5 }
                var gaps = Self.distinctWords(before) >= 4 && index.match(before, minimumWords: 4, minimumConfidence: 0.6)?.surah == m.surah
                    ? interludes(in: before) : []
                // Other speech already heard after the ayah it's found at (a translation read
                // out): the card waits from the start rather than leaving during it. Not for
                // long before another ayah confirms it: in a talk that quoted an ayah, the
                // captions come back within about half a minute.
                if gaps.isEmpty, let at = m.heardAt, otherSpeechAt.contains(where: { $0 > at + 1 }) {
                    gaps = [Self.unconfirmedInterlude(now - at)]
                }
                showQuran(m, at: now, interludes: gaps)
            }
            return
        }
        // Other speech after the ayah being recited (a translation read out after it) before
        // the card knew to wait: it waits now, rather than leaving during it. Two clips of it,
        // not one: a translation takes several, and one stray reply (Whisper's "ویمشیه از love
        // and truth" in Minshawi's al-Mulk) had the card wait at every ayah's end, 5 to 8 s late.
        if !follow.waitsBetweenAyahs, otherSpeechAt.filter({ $0 > follow.heardAt + 1 }).count >= 2 {
            follow.waitsBetweenAyahs = true
            if quranInterludes.isEmpty { quranInterludes = [Self.unconfirmedInterlude(now - follow.heardAt)] }
            quranFollow = follow
            print("[Undersong] quran: other speech after ayah \(follow.ayah): waiting at each ayah's end")
        }
        // The last 12 s; half a minute when the reciter is slow and pauses long.
        let last12 = heard.filter { $0.time >= now - 12 }
        var recent = Self.distinctWords(last12) >= 4 || cloud.isEmpty ? last12 : cloudWords.filter { $0.time >= now - 30 }
        // A basmala after the ayahs followed (past Al-Fatiha's first, which is one): a surah
        // begins. What's said since it is looked up across the Quran; read with the basmala,
        // its "الرحمن الرحيم" lined up with Al-Fatiha's third ayah as going back, and the change
        // to Al-Ikhlas took 12 to 26 s.
        // Over the last half minute, not only the last 12 s: the basmala's clip came back on
        // its own, and Al-Ikhlas's first words 6 s later, by when it was out of them.
        if follow.surah != 1 || follow.ayah >= 2,
           let end = Self.openingEnd(in: (cloud.isEmpty ? recent : cloudWords.filter { $0.time >= now - 30 }).filter { $0.time > follow.heardAt + 0.5 }) {
            let since = heard.filter { $0.time > end + 0.05 }
            // A surah's first ayahs first: "قل هو الله احد" lined up as well in Al-Baqarah 222.
            // Elsewhere only on clearly more words (a reciter resuming mid-surah after one).
            let opening = Self.distinctWords(since) >= 3 ? index.matchOpening(since) : nil
            let anywhere = Self.distinctWords(since) >= 3 ? index.match(since, minimumWords: 3, minimumConfidence: 0.75) : nil
            let chosen = anywhere.map { a in opening.map { a.matchedWords >= $0.matchedWords + 2 && a.confidence >= $0.confidence ? a : $0 } ?? a } ?? opening
            if let m = chosen, m.surah != follow.surah || m.ayah <= 2 {
                print("[Undersong] quran: a basmala, then surah \(m.surah) ayah \(m.ayah)")
                showQuran(m, at: now)
                return
            }
            // Not enough heard since, or the surah's own next words (An-Naml 30 has the
            // basmala in it): only the words since are lined up, not the basmala.
            recent = since
        }
        // Only words heard after the place: the last few it was heard by go in front, so a
        // misheard start of the next ayah still lines up after them ("الذی خلقوا قل الموت
        // والحیات", Husary's 67:2, lined up nowhere on its own, and the card waited 16 s).
        if let first = recent.first?.time, first > follow.heardAt + 0.5 {
            recent = Array(cloudWords.filter { $0.time <= follow.heardAt + 0.5 && $0.time >= follow.heardAt - 20 }.suffix(4)) + recent
        }
        // Around the ayah being recited: a few before (a repeat), more after.
        let lo = max(1, follow.ayah - 3)
        if let near = index.matchLyrics(surah: follow.surah, ayahs: lo...(follow.ayah + 10)),
           var r = QuranIndex.aligner(near).align(QuranIndex.folded(recent), near: follow.ayah - lo, skipAfterPause: QuranIndex.pause),
           r.matchedWords >= 3, r.confidence >= 0.45 {
            r.lineIndex += lo - 1
            r.firstLineIndex = r.firstLineIndex.map { $0 + lo - 1 }
            quranMissSince = nil
            // Nothing newer placed by all the words together: the newest ones on their own, in
            // this ayah. Words the reciter went back over (al-Mulk's "كلما ألقي فيها فوج",
            // heard twice) line up with the first time, and the card ran on from there into an
            // ayah never recited.
            if r.heardAt <= follow.heardAt + 0.5 {
                let newest = QuranIndex.folded(recent.filter { $0.time > follow.heardAt + 0.5 })
                if Self.distinctWords(newest) >= 3,
                   let own = QuranIndex.aligner(near).align(newest, near: follow.ayah - lo, skipAfterPause: QuranIndex.pause),
                   own.matchedWords >= 3, own.confidence >= 0.6, own.lineIndex + lo == follow.ayah,
                   own.wordIndex >= follow.word - 6, own.heardAt > follow.heardAt + 0.5 {
                    if outrunsVoice(follow, ayah: follow.ayah, word: own.wordIndex, heardAt: own.heardAt) { return }
                    advance(&follow, ayah: follow.ayah, word: own.wordIndex, firstAyah: follow.ayah, heardAt: own.heardAt, index: index)
                    return
                }
            }
            guard r.heardAt >= follow.heardAt else { return }
            var ayah = r.lineIndex + 1
            var first = (r.firstLineIndex ?? r.lineIndex) + 1
            // An ayah said more than once in the surah (Ar-Rahman's "فبأي آلاء ربكما تكذبان",
            // 31 times): heard again, it's the next time it comes, not one further on. Said
            // again within a few seconds, it's the same one still.
            if ayah > follow.ayah {
                let text = near.lines[ayah - lo].text
                let same = (follow.ayah...ayah).filter { near.lines.indices.contains($0 - lo) && near.lines[$0 - lo].text == text }
                if same.count > 1, let earliest = same.first {
                    ayah = earliest != follow.ayah ? earliest
                        : r.heardAt - follow.heardAt < 4 ? follow.ayah : same[1]
                    first = min(first, ayah)
                }
            }
            // This ayah's last words heard again (a clip's overlap with the one before it, or the
            // reciter saying them over): not a later ayah ending in the same words. Al-Mulk 10
            // and 11 both end "أصحاب السعير": the 10th's tail heard again, after the sound had
            // ended, put the card on the 11th.
            if ayah > follow.ayah, near.lines.indices.contains(follow.ayah - lo) {
                let again = QuranIndex.folded(recent.filter { $0.time > follow.heardAt + 0.5 })
                    .flatMap { $0.text.split(separator: " ").map(String.init) }
                let said = near.lines[follow.ayah - lo].text.split(separator: " ").map(String.init).prefix(follow.word + 1)
                if !again.isEmpty, again.count <= said.count, Array(said.suffix(again.count)) == again {
                    logUnplaced(r, from: follow, why: "this ayah's last words again")
                    return
                }
            }
            // Into the next ayah on one word of it at the edge of the words heard ("كل ما"
            // lined up with ayah 9's "ما" while ayah 8 was being recited): not until two of
            // its words are in (or all of a one-word ayah).
            if ayah > follow.ayah, r.lastLineWords < min(2, follow.wordCounts[safe: ayah - 1] ?? 2) { return }
            // Far ahead sooner than the reciter gets there (more than twice their pace so far,
            // pauses and all): Ar-Rahman's alike ayahs lined up at the wrong place. More than
            // the next ayah ahead, or back by one or more: only on clear words, not a look-alike.
            let skipped = follow.absolute(ayah: ayah, word: r.wordIndex) - follow.absolute(ayah: follow.ayah, word: follow.word)
            let pace = max(follow.secondsPerWord, follow.overallSecondsPerWord ?? 0)
            if ayah > follow.ayah + 2, Double(skipped) * pace * 0.5 > r.heardAt - follow.heardAt {
                logUnplaced(r, from: follow, why: "too far ahead for the pace")
                return
            }
            // Ahead of the place heard by the next ayah, but not of the card (moved on by the
            // reciter's pauses): Al-Fatiha's 4th ayah, heard as "الحین مالک یوم الدین", 58%,
            // placed nothing while the card showed the 3rd, and the 4th and 5th never showed.
            let shown = quranCardFloor.flatMap { $0.surah == follow.surah ? $0.ayah : nil } ?? follow.ayah
            if ayah > max(follow.ayah, shown) + 1 || ayah < follow.ayah, r.matchedWords < 4 || r.confidence < 0.6 {
                logUnplaced(r, from: follow, why: "not clear enough that far from the place")
                return
            }
            if outrunsVoice(follow, ayah: ayah, word: r.wordIndex, heardAt: r.heardAt) { return }
            advance(&follow, ayah: ayah, word: r.wordIndex, firstAyah: first, heardAt: r.heardAt, index: index)
            return
        }
        #if DEBUG
        // Words heard since the place that line up nowhere near it: what they were, and the
        // best fit (a reply with 67:2's first words in full placed nothing, and the card sat
        // on 67:1 for 15 s).
        let newer = recent.filter { $0.time > follow.heardAt + 0.5 }
        if SimulatedPlay.isOn, Self.distinctWords(newer) >= 3, let newest = newer.last?.time, newest != loggedUnplacedAt {
            loggedUnplacedAt = newest
            let offset = SimulatedPlay.elapsed - SessionClock.now
            let near = index.matchLyrics(surah: follow.surah, ayahs: max(1, follow.ayah - 3)...(follow.ayah + 10))
            let best = near.flatMap { QuranIndex.aligner($0).align(QuranIndex.folded(recent), near: follow.ayah - max(1, follow.ayah - 3)) }
            print(String(format: "[Undersong] quran: not placed at %.1f s, from %d:%d: ", SimulatedPlay.elapsed, follow.ayah, follow.word)
                  + recent.map { "\(QuranIndex.fold($0.text)) (\(Int($0.time + offset)))" }.joined(separator: " ")
                  + (best.map { " → best line \($0.lineIndex + max(1, follow.ayah - 3)) word \($0.wordIndex), \($0.matchedWords) words, \(Int($0.confidence * 100))%, heard at \(Int($0.heardAt + offset))" } ?? " → nothing"))
        }
        #endif
        // Other speech after each ayah (a translation read out): the Quran's words heard
        // since the last ayah, on their own, further on in the surah.
        let ayahs = follow.waitsBetweenAyahs ? recitedWords.filter { $0.time > follow.heardAt + 0.5 && $0.time >= now - 30 } : []
        let further: QuranIndex.Match? = ayahs.isEmpty ? nil : index.match(ayahs, surah: follow.surah, around: follow.ayah).flatMap { $0.ayah <= follow.ayah + 3 ? $0 : nil }
            // Two words of the next ayah or the one after, recited just as written.
            ?? index.match(ayahs, surah: follow.surah, around: follow.ayah, minimumWords: 2, minimumConfidence: 0.9)
                .flatMap { $0.ayah <= follow.ayah + 2 ? $0 : nil }
        if let m = further, m.ayah > follow.ayah, let at = m.heardAt {
            quranMissSince = nil
            advance(&follow, ayah: m.ayah, word: m.word, firstAyah: m.firstAyah, heardAt: at, index: index)
            return
        }
        // Clear speech that isn't here: another surah or another part of this one, or the
        // recitation is over.
        guard Self.distinctWords(recent) >= 5 else { return }
        let lately = heard.filter { $0.time >= now - 15 }
        // Not placed here for a while: another surah's words in order, however misheard, on
        // more of them. (Whisper's "الذا خلقوا موقع موت حيات ليبلوكم ايوكم احسن عملا", al-Mulk's
        // 2nd, reads as few of the Quran's words, and Husary's al-Mulk stayed on At-Taghabun
        // 23 s longer.) Not through a translation read between ayahs.
        let lost = !follow.waitsBetweenAyahs && quranMissSince.map { now - $0 >= 4 } == true
        let elsewhere = index.quranicShare(lately) >= 0.5 ? index.match(lately)
            : lost ? index.match(lately, minimumWords: 6, minimumConfidence: 0.55) : nil
        if let m = elsewhere, m.surah != follow.surah || abs(m.ayah - follow.ayah) > 3 {
            showQuran(m, at: now)
            return
        }
        // Speech that reads as the meaning of the ayahs just recited (a translation read
        // after each, or after several at once): still the recitation, however long.
        let share = meaningShare(last12, surah: follow.surah, around: follow.ayah)
        if SimulatedPlay.isOn, let share, let newest = last12.last?.time, newest != loggedMeaningAt {
            loggedMeaningAt = newest
            print("[Undersong] quran: speech after ayah \(follow.ayah) shares \(Int(share * 100))% of its words with the meaning")
        }
        if let share, share >= Self.meaningShareNeeded {
            quranMissSince = nil
            if !follow.waitsBetweenAyahs {
                follow.waitsBetweenAyahs = true
                quranFollow = follow
                print("[Undersong] quran: a translation after ayah \(follow.ayah): waiting at each ayah's end")
            }
            return
        }
        let since = quranMissSince ?? now
        quranMissSince = since
        // With a translation after each ayah, the next ayah comes after about as long as
        // the translations have taken. Words like the Quran's that don't fit (a slow
        // reciter, misheard) are still the recitation: only other speech ends it soon.
        // An ayah may go unheard among them, so three times that.
        var patience = follow.waitsBetweenAyahs ? min(50, max(15, (quranInterludes.max() ?? 20) * 3)) : 8
        if index.quranicShare(recent) >= 0.45 || recitedAt.map({ now - $0 < 8 }) == true { patience = max(patience, 25) }
        // The words come in clips, seconds after they're said: what's been recited since the
        // last clip hasn't been heard yet (the next ayah, after a short translation).
        if !cloud.isEmpty, let newest = cloudWords.last?.time { patience += min(10, max(0, now - newest)) }
        if now - since > patience { leaveQuran(since: since) }
    }

    /// The pause the clip the place was heard in was cut at, when the place is that clip's
    /// last word and not its ayah's last (see `CloudSinging.pauseCut`).
    private func breathAfterPlace(_ follow: QuranFollow, pauses: [RecitationFollow.VoicePause]) -> RecitationFollow.VoicePause? {
        guard follow.word < (follow.wordCounts[safe: follow.ayah - 1] ?? 1) - 1,
              let cut = singing.pauseCut(after: follow.heardAt - Self.cloudWordLag).map({ $0.at + Self.cloudWordLag }),
              !cloudWords.contains(where: { $0.time > follow.heardAt && $0.time < cut }),
              let toCut = singing.voicedSeconds(from: follow.heardAt, to: cut) else { return nil }
        return pauses.filter { abs($0.at - toCut) < 0.6 }.min { abs($0.at - toCut) < abs($1.at - toCut) }
    }

    /// Heard at the ayah's last word, in a clip cut where the voice paused after it, with the
    /// voice back since: that pause, the ayah's end, as long as the clip cutter heard it,
    /// when the voice's own pauses don't list it (too short for them: Sudais's after al-Mulk
    /// 7, a third of a second, and the card waited for the last word "drawn out", 2.4 s
    /// late). A dip in a drawn-out last word that a clip was cut at stays too short for the
    /// reciter's end (see `RecitationFollow.lastWordDip`).
    private func endAfterLastWord(_ follow: QuranFollow, pauses: [RecitationFollow.VoicePause], now: TimeInterval) -> RecitationFollow.VoicePause? {
        guard follow.word >= (follow.wordCounts[safe: follow.ayah - 1] ?? 1) - 1,
              let found = singing.pauseCut(after: follow.heardAt - Self.cloudWordLag, within: 4) else { return nil }
        let cut = found.at + Self.cloudWordLag
        guard !cloudWords.contains(where: { $0.time > follow.heardAt && $0.time < cut }),
              let toCut = singing.voicedSeconds(from: follow.heardAt, to: cut),
              (singing.voicedSeconds(from: cut, to: now) ?? 0) >= 0.15,
              !pauses.contains(where: { abs($0.at - toCut) < 0.4 }) else { return nil }
        return RecitationFollow.VoicePause(at: toCut, length: found.length)
    }

    /// How much of what was said (its words that carry meaning) is in the translations of
    /// the ayahs around `ayah`: from four before (a translation read after several at once)
    /// to the next one. Nil without four such words or without the translations.
    private func meaningShare(_ words: [HeardWord], surah: Int, around ayah: Int) -> Double? {
        guard let meaning = quranMeaning, meaning.surah == surah, !meaning.words.isEmpty else { return nil }
        let heard = QuranLibrary.meaningTokens(words.map(\.text).joined(separator: " "))
        guard heard.count >= 4 else { return nil }
        let range = max(1, ayah - 4)...max(1, min(meaning.words.count, ayah + 1))
        let pool = range.reduce(into: Set<String>()) { $0.formUnion(meaning.words[safe: $1 - 1] ?? []) }
        return Double(heard.filter { pool.contains($0) }.count) / Double(heard.count)
    }

    /// Translations read out share 75–100% of their words with a known one; a talk 0–40%,
    /// and its paraphrases of the ayah 40–75% (Mufti Taqi Usmani's tafseer of Al-Asr).
    static let meaningShareNeeded = 0.6

    /// The ta'awwudh or basmala written in English letters ("Bismillahirrahmanirrahim"):
    /// Whisper wrote Husary's basmala so, and the clips after it weren't cut short.
    static func isLatinOpening(_ text: String) -> Bool {
        let letters = String(text.lowercased().unicodeScalars.filter { CharacterSet.lowercaseLetters.contains($0) && $0.isASCII })
        return letters.contains("bismilla") || letters.contains("ubillahiminash") || letters.contains("audhubillah")
            || letters.contains("auzubillah") || letters.contains("aoozubillah") || letters.contains("oodhubillah")
    }

    /// When the last ta'awwudh or basmala among `words` ended (the time of its last word).
    static func openingEnd(in words: [HeardWord]) -> TimeInterval? {
        let kept = QuranIndex.withoutOpenings(words)
        guard kept.count < words.count else { return nil }
        var k = 0
        var last: TimeInterval?
        for word in words {
            if k < kept.count, kept[k].time == word.time, kept[k].text == word.text { k += 1 } else { last = word.time }
        }
        return last
    }

    /// The words after the last silence of more than `gap` seconds between two of them.
    static func sinceLastGap(_ words: [HeardWord], gap: TimeInterval) -> [HeardWord] {
        guard let cut = words.indices.dropFirst().last(where: { words[$0].time - words[$0 - 1].time > gap }) else { return words }
        return Array(words[cut...])
    }

    /// Other speech after an ayah, before the next ayah shows it's a translation read after
    /// each (and not a talk that quoted one): taken as a short interlude, so the card waits
    /// through about 25 to 30 s of it (three times this) before the captions come back.
    static func unconfirmedInterlude(_ sinceAyah: TimeInterval) -> TimeInterval {
        min(10, max(8, sinceAyah))
    }

    /// Further on in this ayah or the next than the reciter could have said in the time since
    /// the place heard (pauses and all: their held vowels can count as quiet), at up to twice
    /// their pace (1.6 times, once it's learnt) and 1.5 s more: an engine finishing the ayah
    /// from memory. Scribe gave the rest of al-Mulk 3, fourteen words, for a 4.5 s clip that
    /// held four of them, and the 4th ayah showed 6.6 s early. Left for the next reply, which
    /// says where the reciter is.
    private func outrunsVoice(_ follow: QuranFollow, ayah: Int, word: Int, heardAt: TimeInterval) -> Bool {
        guard !follow.waitsBetweenAyahs, ayah <= follow.ayah + 1 else { return false }
        let span = max(0, heardAt - follow.heardAt)
        let letters = follow.letterPlace(ayah: ayah, word: word) - follow.letterPlace(ayah: follow.ayah, word: follow.word)
        let needed = Double(max(0, letters)) * follow.letterPace
        let could = span * (follow.secondsPerLetter == nil ? 2 : 1.6) + 1.5
        guard needed > could else { return false }
        print(String(format: "[Undersong] quran: %d:%d heard, %.1f s of voice on at the pace, %.1f s after %d:%d: further than said, left for the next reply",
                     ayah, word, needed, span, follow.ayah, follow.word))
        return true
    }

    /// The reciter heard at `ayah` (1-based) and `word` in it, at `heardAt`: the card moves on.
    private func advance(_ follow: inout QuranFollow, ayah: Int, word: Int, firstAyah: Int, heardAt: TimeInterval, index: QuranIndex) {
        // Other speech between the last ayah heard and this one (a translation read out
        // after each ayah).
        if ayah > follow.ayah {
            let ayahStart = heardAt - Double(word + 1) * follow.secondsPerWord
            let between = cloudWords.filter { $0.time > follow.heardAt + 0.5 && $0.time < ayahStart }
            let foreign = between.filter { index.quranicShare([$0]) == 0 }
            if ayahStart - follow.heardAt > 4, Self.distinctWords(foreign) >= 4, Double(foreign.count) >= 0.6 * Double(between.count) {
                // Ayahs unheard between: the time shared among them.
                noteInterlude((ayahStart - follow.heardAt) / Double(ayah - follow.ayah), in: &follow)
            }
        }
        // The next ayah straight after this one, nothing else said between, twice in a row
        // while the card waits at each ayah's end: the reciter goes straight on, and it no
        // longer waits.
        if ayah == follow.ayah + 1, follow.waitsBetweenAyahs {
            if otherSpeechAt.contains(where: { $0 > follow.heardAt + 0.5 && $0 < heardAt }) {
                ayahsStraightOn = 0
            } else {
                ayahsStraightOn += 1
                if ayahsStraightOn >= 2 {
                    follow.waitsBetweenAyahs = false
                    quranInterludes = []
                    ayahsStraightOn = 0
                    print("[Undersong] quran: two ayahs straight on, nothing said between: no longer waiting at each ayah's end")
                }
            }
        }
        let moved = ayah != follow.ayah
        if moved {
            print("[Undersong] quran: \(follow.surah):\(ayah)\(SimulatedPlay.isOn ? String(format: " at %.1f s", SimulatedPlay.elapsed) : "")")
        }
        // The next ayah heard: the longest pause since the last place heard in the one before
        // was where it ended, as long as this reciter's pauses there are.
        if ayah == follow.ayah + 1, !follow.waitsBetweenAyahs, let span = singing.voicedSeconds(from: follow.heardAt, to: heardAt),
           let end = singing.voicePauses(from: follow.heardAt, relativeTo: follow.heardAt).filter({ $0.at <= span }).max(by: { $0.length < $1.length }) {
            follow.noteEndPause(end.length)
        }
        // The pace in seconds of the reciter's voice, pauses left out, as the card moves on by.
        follow.heard(ayah: ayah, word: word, at: heardAt, elapsed: singing.voicedSeconds(from: follow.heardAt, to: heardAt),
                     voicedTotal: singing.voicedTotal(at: heardAt))
        quranFollow = follow
        for a in min(firstAyah, ayah)...ayah where !quranHeard.contains(a) { quranHeard.append(a) }
        if moved { keepRecited() }
    }

    /// Captions: the transcript with the ayahs heard so far, saved at each new ayah, so a
    /// recitation is kept even if the app is closed halfway through it.
    private func keepRecited() {
        guard isCaptions, quranFollow != nil, let identity = captionsSong else { return }
        let transcript = captionsWithRecited()
        guard !transcript.lines.isEmpty else { return }
        save(transcript, for: identity)
    }

    /// Words heard recited, kept two minutes: a recitation with other speech between its
    /// ayahs is found from them on their own.
    private func noteRecited(_ heard: [HeardWord]) {
        let now = SessionClock.now
        // "رضی اللہ عنہم" said in a talk isn't a recitation, though its words are the Quran's.
        // UnderSong just turned to a recitation, a basmala recited before these, none placed
        // yet: "الحمد لله رب العالمين" is kept, as maybe Al-Fatiha's 2nd (see `followQuran`).
        let firstAt = heard.map(\.time).min() ?? now
        let fatihaMayGoOn = praiseMayBeFatiha
            && Self.openingEnd(in: (recitedWords + heard).filter { $0.time >= firstAt - 25 }) != nil
        let words = QuranIndex.withoutHonorifics(heard, keepingPraiseWithin: fatihaMayGoOn ? .max : 0)
        guard !words.isEmpty else { return }
        // A clip heard twice (in its own language, then again as Arabic): its words once.
        let new = words.filter { word in
            let key = QuranIndex.fold(word.text)
            return !recitedWords.contains { abs($0.time - word.time) < 1.5 && QuranIndex.fold($0.text) == key }
        }
        recitedWords = (recitedWords + new).filter { $0.time >= now - 120 }.sorted { $0.time < $1.time }
        recitedAt = now
    }

    /// UnderSong turned to a recitation it heard, and none is placed or was left yet: the
    /// praise after a basmala is Al-Fatiha's 2nd ayah. (In captions it's as likely a talk's
    /// opening, and after a surah the closing said after it.)
    private var praiseMayBeFatiha: Bool {
        recitationFromMusic != nil && quranFollow == nil && quranLeft == nil
    }

    /// The gaps of other speech between recited words (a translation read after each ayah).
    private func interludes(in words: [HeardWord]) -> [TimeInterval] {
        var gaps: [TimeInterval] = []
        // Over 40 s is a talk going on, not one ayah's translation.
        for (a, b) in zip(words, words.dropFirst()) where b.time - a.time > 4 && b.time - a.time <= 40 {
            if otherSpeechAt.contains(where: { $0 > a.time && $0 < b.time }) { gaps.append(b.time - a.time) }
        }
        return gaps
    }

    /// Other speech came between two ayahs, for `gap` seconds. Twice in a row, each short
    /// (a translation read after each ayah, not a talk explaining each at length): the card
    /// waits at each ayah's end through them instead of going back to captions.
    private func noteInterlude(_ gap: TimeInterval, in follow: inout QuranFollow) {
        quranInterludes = Array((quranInterludes + [gap]).suffix(3))
        // Once waiting, one long gap (an ayah unheard, a longer explanation) doesn't end it:
        // two long ones in a row do.
        let last = quranInterludes.suffix(2)
        let waits = follow.waitsBetweenAyahs ? !(last.count == 2 && last.allSatisfy { $0 > 45 })
            : quranInterludes.count >= 2 && last.allSatisfy { $0 <= 30 }
        if waits != follow.waitsBetweenAyahs {
            print("[Undersong] quran: \(Int(gap)) s of other speech between ayahs: " + (waits ? "waiting at each ayah's end" : "no longer waiting"))
        }
        follow.waitsBetweenAyahs = waits
    }

    private func showQuran(_ m: QuranIndex.Match, at now: TimeInterval, interludes seeded: [TimeInterval] = []) {
        guard let plain = quranIndex?.lyrics(surah: m.surah) else { return }
        // The basmala on its own, misheard past `withoutOpenings`: every surah but one opens
        // with it, so it isn't Al-Fatiha until Al-Fatiha goes on. (Placed at 1:1, Al-Mulk's
        // first ayah, heard next, took 4 s more to place as a change of surah.)
        if m.surah == 1, m.ayah <= 1, quranFollow?.surah != 1 { return }
        // A talk quoting the Quran: just the ayahs quoted, in the transcript. Many ayahs one
        // after another with nothing said between are a recitation: its surah, followed.
        if quranFollow == nil, inTalk, quoteRun.surah != m.surah || quoteRun.count < Self.quoteRunIsRecitation {
            showQuote(m, at: now)
            return
        }
        // The surah just left, heard again from the next ayah or two: what came between was
        // said between ayahs (a translation read after each, or a talk on them). The
        // captions of it stay in the transcript, after the ayahs heard before.
        let heardAt = m.heardAt ?? cloudWords.last?.time ?? now
        var interlude: TimeInterval?
        if quranFollow == nil, let left = quranLeft, left.surah == m.surah, now - left.at < Self.quranResumeWindow,
           ((left.ayah + 1)...(left.ayah + 6)).contains(m.ayah) {
            // Ayahs may have gone unheard between: the time between, shared among them.
            interlude = max(0, heardAt - left.heardAt - 3) / Double(m.ayah - left.ayah)
            print("[Undersong] quran: surah \(m.surah) again from ayah \(m.ayah) after ayah \(left.ayah)")
        } else if quranFollow?.surah != m.surah {
            quranInterludes = []
        }
        quranLeft = nil
        if quranFollow == nil, phase == .transcribing {
            captionsBeforeQuran = lyrics
        } else if let current = quranFollow, current.surah != m.surah {
            // Another surah (the next rak'ah of a prayer): the one before joins the transcript.
            captionsBeforeQuran = captionsWithRecited()
        }
        print("[Undersong] quran: surah \(m.surah), ayah \(m.ayah) (\(m.matchedWords) words, \(Int(m.confidence * 100))%)"
              + (SimulatedPlay.isOn ? String(format: " at %.1f s", SimulatedPlay.elapsed) : ""))
        // The same surah from another place: it stays on screen, with the ayahs heard so far
        // kept for the transcript.
        let sameSurah = quranFollow?.surah == m.surah
        let earlier = sameSurah ? quranHeard : []
        let waits = sameSurah && quranFollow?.waitsBetweenAyahs == true
        let tokens = plain.lines.map { TextNormalizer.tokens($0.text) }
        var follow = QuranFollow(surah: m.surah, ayah: m.ayah, word: m.word, heardAt: min(heardAt, now),
                                 wordCounts: tokens.map { max(1, $0.count) },
                                 letters: tokens.map { $0.isEmpty ? [1] : $0.map { max(1, $0.count) } })
        if let total = singing.voicedTotal(at: follow.heardAt) { follow.seedVoiced(total) }
        // The same reciter, in another surah or from another place: their pace and pauses.
        if let reciter = quranFollow ?? reciterLeft.flatMap({ now - $0.at < 300 ? $0.follow : nil }) {
            follow.carryReciter(from: reciter)
        }
        // Not learnt yet: the pace from the words it was found by, first to last.
        if let start = m.start, start.heardAt < follow.heardAt,
           let voiced = singing.voicedTotal(at: start.heardAt), let voicedNow = singing.voicedTotal(at: follow.heardAt) {
            follow.seedPace(fromAyah: start.ayah, word: start.word, voiced: voiced, voicedNow: voicedNow)
        }
        follow.stops = quranStops[m.surah] ?? []
        follow.waitsBetweenAyahs = waits
        if let interlude { noteInterlude(interlude, in: &follow) }
        // Left for other speech and back at the next ayah: a translation between ayahs
        // already, so the card waits through the next one instead of leaving again.
        if let interlude, interlude <= 30, !follow.waitsBetweenAyahs {
            follow.waitsBetweenAyahs = true
            print("[Undersong] quran: \(Int(interlude)) s of other speech before ayah \(m.ayah): waiting at each ayah's end")
        }
        // Found from ayahs with other speech between them: the card waits at each ayah's end.
        // A long gap may hold an ayah that went unheard, so each counts as half a minute at most.
        if !sameSurah, !seeded.isEmpty {
            quranInterludes = Array(seeded.suffix(3).map { min($0, 30) })
            follow.waitsBetweenAyahs = true
            print("[Undersong] quran: other speech between the ayahs heard (" + seeded.map { "\(Int($0)) s" }.joined(separator: ", ")
                  + "): waiting at each ayah's end")
        }
        quranFollow = follow
        quranHeard = earlier + Array(min(m.firstAyah, m.ayah)...m.ayah).filter { !earlier.contains($0) }
        quranMissSince = nil
        guard !sameSurah else { return }
        song = SongIdentity(title: "Surah \(m.surah)", artist: "Quran")
        songLanguage = .arabic
        // Arabic for the phone's recogniser too.
        if transcriber.language != .arabic, micPause == nil { transcriber.start(language: .arabic) }
        Theme.quranFont = settings.quranFont
        lyrics = plain
        phase = .following
        shownSince = now
        Task { await fillQuran(surah: m.surah) }
    }

    /// The surah in the mushaf's script and the chosen font, its name, then its translation
    /// and transliteration as they arrive.
    private func fillQuran(surah: Int) async {
        let font = settings.quranFont
        let target = settings.targetLanguage
        async let info = quranLibrary.surah(surah)
        async let ayahs = quranLibrary.ayahs(surah: surah, font: font)
        let (name, text) = await (info, ayahs)
        guard quranFollow?.surah == surah, var shown = lyrics else { return }
        if let name { song = SongIdentity(title: "Surah \(name.name)", artist: "Quran \(surah) · \(name.meaning)") }
        if let text, text.count == shown.lines.count {
            let before = shown.lines
            shown.lines = text.enumerated().map {
                LyricLine(id: $0.offset, start: nil, text: $0.element, translation: before[$0.offset].translation,
                          transliteration: before[$0.offset].transliteration, source: .user)
            }
            Theme.quranFont = font
            lyrics = shown
        }
        // The translations read out in videos, in the language spoken around the recitation.
        // Not Arabic: a recitation video often starts with the reciter, heard as Arabic,
        // and the translation comes after.
        let around = ([spokenLanguage].compactMap { $0 } + settings.listeningLanguages)
            .first { $0 != .arabic && QuranLibrary.readAloudEditions[$0] != nil }
        if quranMeaning?.surah != surah, let spoken = around {
            Task { [quranLibrary] in
                guard let words = await quranLibrary.meaningWords(surah: surah, language: spoken) else { return }
                if self.quranFollow?.surah == surah { self.quranMeaning = (surah, words) }
            }
        }
        async let meaning = quranLibrary.translation(surah: surah, into: target)
        async let latin = quranLibrary.transliteration(surah: surah)
        let (translation, transliteration) = await (meaning, latin)
        guard quranFollow?.surah == surah, settings.targetLanguage == target, var current = lyrics else { return }
        // None in the language chosen (Arabic itself, or one not offered): no translation,
        // rather than one in the language chosen before.
        let none = QuranLibrary.translationEdition[target] == nil
        for i in current.lines.indices {
            if let t = translation, t.count == current.lines.count { current.lines[i].translation = t[i] } else if none { current.lines[i].translation = nil }
            if let l = transliteration, l.count == current.lines.count { current.lines[i].transliteration = l[i] }
        }
        lyrics = current
    }

    // MARK: The Quran quoted in a talk

    /// Ayahs quoted lately in a talk, so the words still being heard don't add them again.
    private var quotedAyahs: [(surah: Int, ayah: Int, at: TimeInterval)] = []
    /// Ayahs of one surah quoted one after another, nothing said between them.
    private var quoteRun: (surah: Int, count: Int) = (0, 0)
    /// That many ayahs straight on, nothing said between, are a recitation, not a quote.
    static let quoteRunIsRecitation = 6

    /// A talk is going on (what's said written out, not a recitation video): the Quran
    /// quoted in it shows as just the ayahs quoted, not the whole surah.
    private var inTalk: Bool {
        guard isCaptions, phase == .transcribing, spokenLanguage != .arabic, surahsInTitle.isEmpty else { return false }
        let spoken = (lyrics?.lines ?? []).filter { $0.note?.hasPrefix("Quran ") != true }.count
        return spoken >= 3 || religiousTalk && spoken >= 1
    }

    static func quoteNote(surah: Int, ayah: Int) -> String { "Quran \(surah):\(ayah)" }

    /// Every ayah in Latin letters (see `QuranLatinIndex`), once a talk's captions are in them.
    private var quranLatin: QuranLatinIndex?
    private var quranLatinLoading = false

    /// A talk's captions in Latin letters quoting the Quran ("Allah says, wa ma khalaqtul
    /// jinna wal insa illa liyabudun"): the ayah quoted shows under them, in the mushaf's
    /// script with its trusted translation, as a quote heard in Arabic does.
    private func findQuoteInLatinLetters() {
        guard isCaptions, quranFollow == nil, inTalk, let lines = lyrics?.lines, let last = lines.last,
              last.note == nil, Script.detect(in: last.text) == .latin else { return }
        guard let index = quranLatin else {
            guard !quranLatinLoading, QuranLibrary.isAvailable else { return }
            quranLatinLoading = true
            Task { [weak self, quranLibrary] in
                let built = await quranLibrary.latinIndex()
                self?.quranLatin = built
                self?.findQuoteInLatinLetters()
            }
            return
        }
        // A quote can start on the line before (its last few words).
        let previous = lines.dropLast().last.flatMap { $0.note == nil ? $0 : nil }
        let before = previous.map { $0.text.split(separator: " ").suffix(8).joined(separator: " ") }
        let text = [before, last.text].compactMap { $0 }.joined(separator: " ")
        let line = QuoteLine(id: last.id, text: last.text, from: before.map { QuranLatinIndex.words($0).count } ?? 0,
                             previous: previous.map { ($0.id, $0.text, QuranLatinIndex.words($0.text).count) })
        // Lined up off the main thread (a few milliseconds, every caption line).
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let hit = index.match(text) else { return }
            await self?.showLatinQuote(hit, in: line)
        }
    }

    /// Caption lines quoting the Quran in Latin letters, by id: the line as written, and as
    /// it's translated, the quote as a reference ("…the Quran says next (Quran 39:18)"). The
    /// ayah shows under it with its trusted translation; the translator would only spell it
    /// out in the target's letters, or carry it into the next lines' meanings.
    private var quotedLines: [Int: (text: String, translated: String)] = [:]

    /// The caption line a quote was looked for in, its words counted from `from` in the text
    /// lined up, after the end of the line before (`previous`, with its words).
    private struct QuoteLine: Sendable {
        let id: Int
        let text: String
        let from: Int
        let previous: (id: Int, text: String, words: Int)?
    }

    private func showLatinQuote(_ hit: QuranLatinIndex.Hit, in line: QuoteLine) {
        guard isCaptions, quranFollow == nil, inTalk else { return }
        let now = SessionClock.now
        print("[Undersong] quran: a quote in Latin letters: \(hit.surah):\(hit.ayah) (\(hit.letters) letters, \(Int(hit.identity * 100))% alike)")
        // The quote's words as its reference, in the line it begins in; in the line it ends
        // in, if another, left out (a talk's "…next Ulaika hadahumullah wa ulaika hum ulul" |
        // "albab, these are the ones…": found once "albab" came, in the line after).
        let reference = "(\(Self.quoteNote(surah: hit.surah, ayah: hit.ayah)))"
        let start = hit.words.lowerBound, end = hit.words.upperBound
        if start < line.from, let previous = line.previous {
            let offset = previous.words - line.from
            quote(previous.id, previous.text, words: (offset + max(0, start))...(offset + min(end, line.from - 1)), as: reference)
            if end >= line.from { quote(line.id, line.text, words: 0...(end - line.from), as: "") }
        } else if end >= line.from {
            quote(line.id, line.text, words: (start - line.from)...(end - line.from), as: reference)
        }
        showQuote(QuranIndex.Match(surah: hit.surah, ayah: hit.ayah, confidence: hit.identity, matchedWords: max(1, hit.letters / 4),
                                   firstAyah: hit.ayah, heardAt: now), at: now)
    }

    /// A line's quote, to be translated as `replacement`; translated again if it was already,
    /// with the quote spelled out.
    private func quote(_ id: Int, _ text: String, words: ClosedRange<Int>, as replacement: String) {
        guard words.lowerBound >= 0 else { return }
        var translated = QuranLatinIndex.replacing(words, in: text, with: replacement)
        if replacement.isEmpty {
            translated = String(translated.trimmingCharacters(in: .whitespaces).drop { $0.isWhitespace || $0.isPunctuation })
        }
        quotedLines[id] = (text, translated)
        // Asked again with the reference (an answer on its way for the quote spelled out is
        // no longer taken).
        if let i = lyrics?.lines.firstIndex(where: { $0.id == id && $0.text == text }) {
            Task { await translate(lines: [i]) }
        }
    }

    /// A line as it's sent to be translated: a quote in it as its reference, and, as context,
    /// a quoted ayah (the mushaf's text, translated already) as just its reference.
    /// A meaning worse than another for the same words: with something wrong the other
    /// hasn't, or well under two thirds as long (a clause left out), unless the other ran on
    /// far past its line.
    static func worse(_ meaning: String, than other: String, for line: String, target: SongLanguage) -> Bool {
        func problem(_ m: String) -> TranslationCheck.Problem? { TranslationCheck.problem(meaning: m, source: line, target: target, hadContext: false) }
        if problem(meaning) != nil, problem(other) == nil { return true }
        return problem(other) == nil && Double(meaning.count) < Double(other.count) * 0.6 && other.count <= line.count * 2
    }

    /// A meaning for a line grown from `earlier` (its words, then more) that has under half
    /// the words of the meaning `earlier` had: most of it left out ("اللہ تعالیٰ نے فرمایا:
    /// میرے ذکر سے محرومی" for a 20-word line whose first 17 words had a full meaning).
    static func lostMost(_ meaning: String, than other: String, otherFor earlier: String, line: String) -> Bool {
        let had = other.split(whereSeparator: \.isWhitespace).count
        return line != earlier && line.hasPrefix(earlier) && had >= 6 && meaning.split(whereSeparator: \.isWhitespace).count * 2 < had
    }

    private func textForTranslating(_ line: LyricLine, context: Bool = false) -> String {
        if let quoted = quotedLines[line.id], quoted.text == line.text { return quoted.translated }
        if context, let note = line.note, note.hasPrefix("Quran ") { return "(" + (note.components(separatedBy: " · ").first ?? note) + ")" }
        return line.text
    }

    static func isQuote(_ line: LyricLine, surah: Int, ayah: Int) -> Bool {
        let key = quoteNote(surah: surah, ayah: ayah)
        return line.note == key || line.note?.hasPrefix(key + " ") == true
    }

    /// Words heard (a line written out) that are mostly the Quran's.
    private func mostlyQuran(_ text: String) -> Bool {
        guard let index = quranIndex else { return false }
        let words = text.split(whereSeparator: \.isWhitespace).map { HeardWord(text: String($0), time: 0) }
        return words.count >= 4 && index.quranicShare(words) >= 0.65
    }

    /// A talk quotes the Quran: the ayahs quoted join the transcript, in the mushaf's script
    /// with the trusted translation, in place of the quote as it was heard. The surah's
    /// next ayahs, quoted on, join it too.
    private func showQuote(_ m: QuranIndex.Match, at now: TimeInterval) {
        guard var captions = lyrics, let plain = quranIndex?.lyrics(surah: m.surah) else { return }
        quotedAyahs.removeAll { now - $0.at > 120 }
        let heardAt = m.heardAt ?? cloudWords.last?.time ?? now
        let ayahs = (min(m.firstAyah, m.ayah)...m.ayah).filter { a in
            plain.lines.indices.contains(a - 1) && !quotedAyahs.contains { $0.surah == m.surah && $0.ayah == a }
        }
        // Where the quote is: its next ayahs, quoted on, are looked for from here.
        let left = quranLeft?.surah == m.surah ? quranLeft : nil
        quranLeft = (m.surah, max(m.ayah, left?.ayah ?? 0), max(heardAt, left?.heardAt ?? heardAt), now)
        guard !ayahs.isEmpty else { return }
        // The quote as it was heard, just written out: the ayahs take its place.
        var dropped = 0
        while dropped < 4, let last = captions.lines.last, last.note?.hasPrefix("Quran ") != true, mostlyQuran(last.text) {
            captions.lines.removeLast()
            dropped += 1
        }
        var ids: [Int] = []
        for a in ayahs {
            let line = LyricLine(id: captions.lines.count, start: nil, text: plain.lines[a - 1].text,
                                 note: Self.quoteNote(surah: m.surah, ayah: a), source: .audio)
            captions.lines.append(line)
            ids.append(line.id)
            quotedAyahs.append((m.surah, a, now))
        }
        lyrics = captions
        lastCaptionLine = nil
        lastFlushedCaption = nil
        if let last = captions.lines.last { position = .init(lineIndex: last.id, lineProgress: 1, wordIndex: last.words.count - 1) }
        quoteRun = quoteRun.surah == m.surah ? (m.surah, quoteRun.count + ayahs.count) : (m.surah, ayahs.count)
        print("[Undersong] quran: the talk quotes \(m.surah):\(ayahs.map(String.init).joined(separator: ",")) (\(m.matchedWords) words, \(Int(m.confidence * 100))%): "
              + "the ayahs shown, not the whole surah" + (dropped > 0 ? ", in place of \(dropped) lines heard" : "")
              + (SimulatedPlay.isOn ? String(format: " at %.1f s", SimulatedPlay.elapsed) : ""))
        keepCaptions()
        Task { await fillQuote(surah: m.surah, ayahs: ayahs, ids: ids) }
    }

    /// The quoted ayahs in the chosen font, with the surah's name, their trusted translation
    /// and their transliteration (the translator's, when there's none in the language chosen).
    private func fillQuote(surah: Int, ayahs: [Int], ids: [Int]) async {
        let font = settings.quranFont
        let target = settings.targetLanguage
        async let info = quranLibrary.surah(surah)
        async let texts = quranLibrary.ayahs(surah: surah, font: font)
        async let meaning = quranLibrary.translation(surah: surah, into: target)
        async let latin = quranLibrary.transliteration(surah: surah)
        let (name, text, translation, transliteration) = await (info, texts, meaning, latin)
        guard settings.targetLanguage == target, var current = lyrics else { return }
        var untranslated: [Int] = []
        for (a, id) in zip(ayahs, ids) {
            guard let i = current.lines.firstIndex(where: { $0.id == id }), Self.isQuote(current.lines[i], surah: surah, ayah: a) else { continue }
            func at(_ list: [String]?) -> String? { list.flatMap { $0.indices.contains(a - 1) ? $0[a - 1] : nil } }
            let meant = at(translation)
            let line = LyricLine(id: id, start: nil, text: at(text) ?? current.lines[i].text, translation: meant,
                                 transliteration: at(transliteration),
                                 note: Self.quoteNote(surah: surah, ayah: a) + (name.map { " · \($0.name)" } ?? ""), source: .audio)
            current.lines[i] = line
            if meant != nil { refinedLineTexts[id] = line.text } else { untranslated.append(id) }
        }
        lyrics = current
        keepCaptions()
        if !untranslated.isEmpty, target != .arabic { await translate(lines: untranslated) }
    }

    /// The Quran font was changed in settings: show the surah in it.
    func quranFontChanged() {
        guard let follow = quranFollow else { return }
        Task { await fillQuran(surah: follow.surah) }
    }

    /// The captions written before the recitation, then the ayahs heard of the surah being
    /// followed, with the few between them that were recited but not caught.
    private func captionsWithRecited() -> Lyrics {
        let surahLines = lyrics?.lines ?? []
        var captions = captionsBeforeQuran ?? Lyrics(lines: [], language: spokenLanguage ?? settings.listeningLanguages.first, source: .audio)
        var recited: [Int] = []
        for ayah in Set(quranHeard).sorted() {
            if let previous = recited.last, ayah - previous > 1, ayah - previous <= 4 { recited += (previous + 1)..<ayah }
            recited.append(ayah)
        }
        let surah = quranFollow?.surah ?? 0
        for ayah in recited where surahLines.indices.contains(ayah - 1)
            && !captions.lines.contains(where: { Self.isQuote($0, surah: surah, ayah: ayah) }) {
            let line = surahLines[ayah - 1]
            captions.lines.append(LyricLine(id: captions.lines.count, start: nil, text: line.text, translation: line.translation,
                                            transliteration: line.transliteration, source: .audio))
        }
        return captions
    }

    /// The recitation is over: back to captions, with the ayahs heard in the transcript and
    /// what's been said since it ended.
    private func leaveQuran(since: TimeInterval) {
        guard let follow = quranFollow else { return }
        print("[Undersong] quran: surah \(follow.surah) is no longer being recited: back to captions"
              + (SimulatedPlay.isOn ? String(format: " at %.1f s (missed since %.1f s ago)", SimulatedPlay.elapsed, SessionClock.now - since) : ""))
        let captions = captionsWithRecited()
        quranLeft = (follow.surah, follow.ayah, follow.heardAt, SessionClock.now)
        reciterLeft = (follow, SessionClock.now)
        quranFollow = nil
        quranHeard = []
        captionsBeforeQuran = nil
        quranMissSince = nil
        Theme.quranFont = nil
        song = captionsSong ?? SongIdentity(title: "Captions", artist: "Live captions")
        // The recitation made the clips sound Arabic: what's said next is heard afresh.
        if spokenLanguage == .arabic, settings.listeningLanguages.first != .arabic {
            spokenLanguage = nil
            heardLanguages = []
            languageSettled = false
        }
        songLanguage = spokenLanguage ?? settings.listeningLanguages.first
        if let language = songLanguage, transcriber.language != language, micPause == nil { transcriber.start(language: language) }
        lyrics = captions
        phase = .transcribing
        lastCaptionLine = nil
        lastCaptionWordAt = nil
        position = captions.lines.last.map { .init(lineIndex: $0.id, lineProgress: 1, wordIndex: $0.words.count - 1) }
        for clip in cloudClips where clip.time >= since - 1 { appendHeardLine(clip.text) }
    }

    private func startMic() throws {
        // The app's own player gives the video's exact time: nothing to hear. Without the
        // mic, a video's own captions are all there is.
        if embeddedVideo != nil || micRefused {
            micPause = nil
            return
        }
        // A simulated play hears only the test video's sound (the Simulator's mic input
        // aborts the app), as screen reading's phone sound.
        if SimulatedPlay.isOn {
            micPause = nil
            #if DEBUG
            if SimulatedPlay.feedsMic {
                audio.startSimulated()
                print("[Undersong] simulated play: the test sound through the mic's path")
                return
            }
            #endif
            print("[Undersong] simulated play: no mic, only the phone's sound")
            return
        }
        try audio.start()
        print("[Undersong] mic started, format \(audio.format)")
        micPause = nil
        if let language = songLanguage { transcriber.start(language: language) }
    }

    /// Follows Apple Music directly: no mic needed.
    private func syncWithAppleMusic() async {
        // A simulated play has no Apple Music, and asking raises iOS's media question.
        if SimulatedPlay.isOn || embeddedVideo != nil { return }
        lastAppleMusicSync = SessionClock.now
        guard let now = NowPlayingService.appleMusic(), now.isPlaying else { return }
        await identified(now.identity, songTime: now.position, speed: 1, artwork: nil, at: SessionClock.now, viaMic: false)
    }

    private func callChanged(onCall: Bool) {
        guard isActive else { return }
        if onCall {
            if audio.isRunning { audio.stop() }
            if !hearsPhoneSound { transcriber.stop() }
            micPause = .onCall
        } else if micPause != nil {
            resumeMic()
        }
    }

    /// Tries to get the mic back after a call or another app let go of it.
    private func resumeMic() {
        lastMicRetry = SessionClock.now
        do {
            try startMic()
            syncNote = nil
            quietSince = nil
        } catch {
            micPause = calls.isOnCall ? .onCall : .busy
        }
    }

    /// Captions stopped with words still being heard online: until then, they're added to the
    /// transcript as they come back (see `stop`).
    private var captionsFinishUntil: TimeInterval = 0

    func stop(keepPiP: Bool = false) {
        offerRating()
        // Captions: what was said since the last clip goes now, and the replies still out are
        // written into the transcript as they come (the last sentence before Stop was lost).
        if isCaptions, phase == .transcribing, quranFollow == nil {
            captionsFinishUntil = SessionClock.now + 15
            singing.sendHeldTalk(at: SessionClock.now, flush: true)
        }
        loop?.cancel()
        loop = nil
        pip.setListening(false)
        appAudio.stop()
        hearsPhoneSound = false
        audio.stop()
        transcriber.stop()
        liveActivity.end()
        micPause = nil
        phase = .idle
        if keepPiP, pip.isActive {
            idleLoop?.cancel()
            idleLoop = Task { [weak self] in
                while !Task.isCancelled, let self, !self.isActive, self.pip.isActive {
                    self.pip.render(session: self, settings: self.settings)
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        } else {
            pip.stop()
            // The preview on the home screen: not still "Listening…".
            pip.render(session: self, settings: settings)
        }
    }

    /// Shows lyrics the user pasted or imported, then lines them up with the audio.
    /// Turns on community lyrics (LRCLIB, fetched on this phone) and looks up the current song.
    func lookUpCommunityLyrics() async {
        settings.useCommunityLyrics = true
        guard let song, phase == .transcribing else { return }
        isLookingUp = true
        defer { isLookingUp = false }
        if let found = await lyricsFinder.find(song) {
            await present(found.lyrics, for: song)
            syncNote = nil
        } else {
            syncNote = "No open lyrics source has this song yet. You can paste the lyrics instead."
        }
    }
    private(set) var isLookingUp = false

    func usePastedLyrics(_ text: String, title: String, artist: String) async {
        // A mashup's song list with times ("Song: (0:22 - 1:05), (6:44 - 7:06)"), not lyrics.
        if Self.looksLikeSongList(text), let timeline = MashupTimeline.parse(text) {
            await useMashupList(timeline, text: text)
            return
        }
        let identity = SongIdentity(title: title.isEmpty ? "Pasted lyrics" : title, artist: artist)
        let parsed = text.contains("[0") ? LRCParser.parse(text, source: .user) : LRCParser.plain(text, source: .user)
        if !isActive { await start() }
        song = identity
        await gate(identity) { [weak self] in await self?.present(parsed, for: identity) }
    }

    /// Opens a song from the library (always free) and listens to keep it in sync.
    func open(_ saved: SavedSong) async {
        guard let lyrics = savedLyrics(saved) else { return }
        if !isActive { await start() }
        let identity = SongIdentity(title: saved.title, artist: saved.artist)
        song = identity
        await present(lyrics, for: identity, alreadyTranslated: Self.isTranslated(lyrics, saved: saved, target: settings.targetLanguage))
    }

    // MARK: - The app's own YouTube player

    /// The video playing in Undersong's own YouTube player (YouTube's official embedded
    /// player), when that's what is playing.
    private(set) var embeddedVideo: EmbeddedVideo?
    private var embeddedPausedAt: TimeInterval?
    private var lastEmbeddedLog: TimeInterval = 0

    /// Follows a video in the app's own player: its title names the song, as a title read
    /// off the screen would, and the player's clock places the lyrics. No mic needed.
    func watch(_ video: EmbeddedVideo) async {
        if isActive { stop() }
        embeddedVideo = video
        embeddedMap = nil
        embeddedPausedAt = SessionClock.now
        await start()
        guard isActive else { return }
        print("[Undersong] the app's own player: \"\(video.title)\" by \(video.channel), \(Int(video.duration)) s")
        screenChannel = (video.channel, video.title)
        if video.duration > 20 { playerDuration = (video.duration, video.title) }
        // A video mapped before (a remix, a slowed upload): its song, copy and every line's
        // place are known, no title lookup or listening needed.
        if let map = await fetchVideoMap(video.id), embeddedVideo?.id == video.id, isActive,
           let lyrics = await communityRecord(map.recordID), lyrics.isSynced, embeddedVideo?.id == video.id {
            print("[Undersong] the app's own player: a timing map for this video (\(map.cues.count) cues, LRCLIB \(map.recordID), \(String(format: "%.2f", map.rate))x)")
            embeddedMap = map
            lastScreenTitle = video.title
            let identity = SongIdentity(title: map.title, artist: map.artist, duration: lyrics.duration)
            medley = MedleyTracker()
            songLyrics = [:]
            songIdentities = [:]
            song = identity
            songIdentities[identity.stableKey] = identity
            songStartedAt = SessionClock.now
            await gate(identity) { [weak self] in await self?.present(lyrics, for: identity, sourceName: "LRCLIB") }
            return
        }
        noteScreenTitle(video.title)
    }

    /// The timing map of the video in the app's own player, when it has one (see `VideoMap`).
    private var embeddedMap: VideoMap?
    private var lastWatchUnplacedLog: TimeInterval = 0

    private func fetchVideoMap(_ id: String) async -> VideoMap? {
        // Timed on this phone (see `finishTiming`): the listener's own taps come first.
        if let data = SharedStore.defaults.data(forKey: Self.localMapKey(id)), let mine = try? JSONDecoder().decode(VideoMap.self, from: data) {
            return mine
        }
        guard let base = CloudConfig.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("v1/videomap"), resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 6)
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(VideoMap.self, from: data)
    }

    // MARK: A mapped video playing in another app

    /// The video on screen (the YouTube app) has a timing map (made by listeners tapping
    /// along, see `VideoMap`): where the video is gets found from what's heard (see
    /// `VideoMapAligner`), then the map places every line, a remix's jumps and beats
    /// included, the same as in the app's own player.
    private var listenAligner: VideoMapAligner?
    /// The screen title the map was looked up for.
    private var listenMapTitle: String?
    private var listenMapLookups = Set<String>()
    private var listenAlignerLocked = false

    /// Looks up the video on screen and its map (once per title).
    private func lookUpListenMap(_ title: String) {
        guard embeddedVideo == nil, listenMapLookups.insert(title).inserted else { return }
        Task { [weak self] in
            guard let self, let video = await self.lookUpVideo(title), Self.isSameVideo(video.title, shownAs: title),
                  let map = await self.fetchVideoMap(video.id), self.lastScreenTitle == title, self.embeddedVideo == nil else { return }
            self.listenAligner = VideoMapAligner(map: map)
            self.listenMapTitle = title
            self.listenAlignerLocked = false
            print("[Undersong] video map for the video on screen (\(video.id)): \(map.cues.count) cues, LRCLIB \(map.recordID); finding where it is from what's heard")
            await self.useListenMapCopy()
        }
    }

    private var listenMapCopiesTried = Set<String>()

    /// The map's times are in one LRCLIB copy of the song: when another copy of the same
    /// song is showing (a remembered one), switch to the map's, on the same line.
    private func useListenMapCopy() async {
        guard let map = listenAligner?.map, let shown = lyrics, shown.recordID != map.recordID, let song, phase == .following,
              listenMapCopiesTried.insert("\(lastScreenTitle ?? "")|\(map.recordID)").inserted,
              let copy = await communityRecord(map.recordID), copy.isSynced,
              self.song?.stableKey == song.stableKey, listenAligner?.map.recordID == map.recordID else { return }
        // The same song: most of the map's copy's lines are lines showing now.
        let showing = Set(shown.lines.map { TextNormalizer.normalize($0.text) }.filter { !$0.isEmpty })
        let theirs = copy.lines.map { TextNormalizer.normalize($0.text) }.filter { !$0.isEmpty }
        let shared = theirs.filter { showing.contains($0) }.count
        guard !theirs.isEmpty, Double(shared) / Double(theirs.count) >= 0.6 else {
            print("[Undersong] video map: its LRCLIB \(map.recordID) isn't the song showing (\(shared) of \(theirs.count) lines shared): not used")
            listenAligner = nil
            return
        }
        // Same place: the line showing, found by its text in the map's copy.
        let now = SessionClock.now
        var songTime: TimeInterval?
        if let line = currentLine, let index = copy.lines.firstIndex(where: { TextNormalizer.normalize($0.text) == TextNormalizer.normalize(line.text) }) {
            songTime = copy.lines[index].start
        }
        print("[Undersong] video map: switching to its LRCLIB \(map.recordID) (\(shared) of \(theirs.count) lines shared with LRCLIB \(shown.recordID.map(String.init) ?? "-"))")
        await present(copy, for: song, songTime: songTime.map { $0 + (SessionClock.now - now) }, sourceName: "LRCLIB")
    }

    /// The map in use for the video on screen, when it's for the lyrics showing and placed.
    private var placedListenMap: (aligner: VideoMapAligner, lyrics: Lyrics)? {
        guard embeddedVideo == nil, let aligner = listenAligner, aligner.offset != nil, listenMapTitle == lastScreenTitle,
              let shown = lyrics, shown.recordID == aligner.map.recordID else { return nil }
        return (aligner, shown)
    }

    /// The song was heard at `lyricTime` (in the lyrics' own time) at `clock`.
    /// `places`: every place in the lyrics the words fit (a repeated hook), when more than one.
    private func noteHeard(lyricTime: TimeInterval, at clock: TimeInterval, weight: Double = 1, places: [TimeInterval] = [], fromWords: Bool = true) {
        guard listenAligner != nil, listenMapTitle == lastScreenTitle else { return }
        // The words are checked every few seconds over the last 20 s: a check whose newest
        // word is one already counted heard nothing new, and isn't another reading.
        if fromWords {
            guard clock - lastWordsNotedAt >= 3 else { return }
            lastWordsNotedAt = clock
        }
        // Another copy showing (the song was found after the map): switch, then listen on.
        guard lyrics?.recordID == listenAligner?.map.recordID else { Task { await useListenMapCopy() }; return }
        let before = listenAligner?.offset
        // A repeated part votes for its chosen place at half weight; voting for all its
        // places made chance agreements with stray readings.
        let w = places.count > 1 ? min(weight, 0.5) : weight
        listenAligner?.add(lyricTime: lyricTime, atClock: clock, weight: w)
        #if DEBUG
        if before == nil, let a = listenAligner {
            let at = SimulatedPlay.isOn ? SimulatedPlay.elapsed - (SessionClock.now - clock) : clock
            let leaders = a.leaders.map { "\(String(format: "%.1f", clock + $0.offset)) s (\(String(format: "%.2f", $0.weight)), \($0.readings))" }.joined(separator: ", ")
            print("[Undersong] video map: reading song \(String(format: "%.1f", lyricTime)) heard \(String(format: "%.1f", at)) s weight \(String(format: "%.2f", w)); video then at \(leaders.isEmpty ? "no place" : leaders)\(a.offset == nil ? "" : ": placed")")
        }
        #endif
        logListenAligner(before: before, at: clock)
    }

    private var lastWordsNotedAt: TimeInterval = -.infinity

    private func logListenAligner(before: TimeInterval?, at clock: TimeInterval) {
        guard let after = listenAligner?.offset else { return }
        if before == nil || abs(after - (before ?? after)) > 1.5 {
            listenAlignerLocked = true
            print("[Undersong] video map: the video on screen is at \(String(format: "%.1f", clock + after)) s\(before == nil ? "" : " (moved)")")
        }
    }

    // MARK: Keeping the shown line steady

    /// The line (or break) on the card, and a different one waiting to be shown.
    private var steadyShown: LyricsTracker.Position?
    private var steadyPending: (index: Int, isBreak: Bool, since: TimeInterval)?
    private var lastSteadyLog: TimeInterval = 0
    /// How long a change that isn't the song simply moving on must last before it's shown.
    static let steadyDwell: TimeInterval = 1.5

    /// Moving on to the next line (or from a break to the line it announced) shows at once.
    /// Anything else (going back, skipping ahead, a line turning into a break and back) shows
    /// only once it has lasted `steadyDwell`: a remix's loud beat can make the voice
    /// detector, the words or the clock flip back and forth on every kick, and the card and
    /// Full lyrics would bounce up and down with it. A real jump still shows, a moment later.
    private func steady(_ proposed: LyricsTracker.Position?, at now: TimeInterval) -> LyricsTracker.Position? {
        guard let proposed, let shown = steadyShown, lyrics?.lines.indices.contains(shown.lineIndex) == true else {
            steadyShown = proposed
            steadyPending = nil
            return proposed
        }
        let same = proposed.lineIndex == shown.lineIndex && proposed.isBreak == shown.isBreak
        // The next line, or the one after a blank line or two.
        let lines = lyrics?.lines ?? []
        let blanksBetween = proposed.lineIndex > shown.lineIndex + 1 && proposed.lineIndex - shown.lineIndex <= 3
            && (shown.lineIndex + 1..<proposed.lineIndex).allSatisfy { lines[safe: $0]?.text.trimmingCharacters(in: .whitespaces).isEmpty ?? false }
        let movesOn = !proposed.isBreak && (shown.isBreak ? proposed.lineIndex == shown.upcomingLineIndex
                                                          : proposed.lineIndex == shown.lineIndex + 1 || blanksBetween)
        if same || movesOn {
            steadyShown = proposed
            steadyPending = nil
            return proposed
        }
        // A jump that then moves on line by line is still the same jump: it keeps its time.
        if var pending = steadyPending, !pending.isBreak, !proposed.isBreak, proposed.lineIndex == pending.index + 1 {
            pending.index = proposed.lineIndex
            steadyPending = pending
        }
        if let pending = steadyPending, pending.index == proposed.lineIndex, pending.isBreak == proposed.isBreak {
            if now - pending.since >= Self.steadyDwell {
                steadyShown = proposed
                steadyPending = nil
                return proposed
            }
        } else {
            if let pending = steadyPending, now - lastSteadyLog > 10 {
                lastSteadyLog = now
                print("[Undersong] steady: held line \(shown.lineIndex)\(shown.isBreak ? " (break)" : "") against a flip to \(pending.index)\(pending.isBreak ? " (break)" : "") then \(proposed.lineIndex)\(proposed.isBreak ? " (break)" : "")")
            }
            steadyPending = (proposed.lineIndex, proposed.isBreak, now)
        }
        // Held: the shown line stays, finished (karaoke fully lit) rather than rewinding.
        if shown.isBreak { return shown }
        return .init(lineIndex: shown.lineIndex, lineProgress: max(shown.lineProgress, proposed.lineIndex == shown.lineIndex ? proposed.lineProgress : 1),
                     wordIndex: shown.wordIndex)
    }

    // MARK: Timing a video by hand

    /// Tapping along: each tap says "this line starts now" in the video playing here. The
    /// taps make the video's timing map (see `VideoMap`), used at once on this phone and
    /// shared, so a remix no one could time automatically gets timed by its listeners.
    /// Only times and the copy's id leave the phone, never lyric text.
    private(set) var timingTaps: [VideoMap.Cue]?
    /// The line the next tap marks.
    private(set) var timingNextLine: Int?
    /// Taps come a moment after the line starts (seeing it, then tapping).
    static let tapReaction: TimeInterval = 0.25
    /// The video's speed against the lyrics while timing, for the "next line in" cue.
    private var timingRate: Double = 1
    /// What the last finished timing earned, for the thank-you card (cleared when it's seen).
    var timingReward: TimingReward?

    /// The line tapped last, for the cue above the next one.
    var timingPreviousLine: Int? {
        guard let last = timingTaps?.last, !last.isBeat, let lyrics else { return nil }
        return lyrics.lines.firstIndex { $0.start == last.lyricTime }
    }

    /// When the next line should come, from the song's own spacing of the last tapped line
    /// and the next one: `progress` runs from 0 at the last tap to 1 when the line is due,
    /// past 1 once it's late. Nil before the first tap, after "No singing", or when the
    /// lines are far apart in the song (a remix jumping around).
    var timingCue: (progress: Double, secondsLeft: TimeInterval)? {
        guard let last = timingTaps?.last, !last.isBeat, let lyrics, let next = timingNextLine,
              lyrics.lines.indices.contains(next), let nextStart = lyrics.lines[next].start,
              let now = embeddedVideoTime else { return nil }
        let gap = (nextStart - last.lyricTime) / max(0.5, timingRate)
        guard gap > 0.5, gap < 25 else { return nil }
        let elapsed = now - (last.video + Self.tapReaction * embeddedPlaybackRate)
        return (max(0, elapsed / gap), gap - elapsed)
    }

    static func localMapKey(_ id: String) -> String { "videoMap.mine." + id }

    var canTimeVideo: Bool { embeddedVideo != nil && lyrics?.isSynced == true && lyrics?.recordID != nil }

    /// Starts timing from the video's beginning (the view plays it from 0 after a count-in).
    func startTiming() {
        guard canTimeVideo, let lyrics else { return }
        timingTaps = []
        timingReward = nil
        timingRate = embeddedMap?.rate ?? song.map { videoRate(for: $0) } ?? 1
        timingNextLine = lyrics.lines.firstIndex { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        print("[Undersong] timing by hand: started")
    }

    /// A slip: the video went back to `time`, so the taps from there on are dropped and
    /// the next line is the first one they had marked.
    func rewindTiming(to time: TimeInterval) {
        guard let taps = timingTaps, let lyrics else { return }
        let reaction = Self.tapReaction * embeddedPlaybackRate
        let dropped = taps.filter { $0.video >= time - reaction }
        timingTaps = taps.filter { $0.video < time - reaction }
        if let first = dropped.first(where: { !$0.isBeat }), let index = lyrics.lines.firstIndex(where: { $0.start == first.lyricTime }) {
            timingNextLine = index
        }
    }

    /// This video timed on this phone before, part way or fully: it can be picked up again.
    private var savedTiming: VideoMap? {
        guard let video = embeddedVideo, let lyrics, let data = SharedStore.defaults.data(forKey: Self.localMapKey(video.id)),
              let map = try? JSONDecoder().decode(VideoMap.self, from: data), map.recordID == lyrics.recordID,
              map.cues.filter({ !$0.isBeat }).count >= 3 else { return nil }
        return map
    }

    /// Where a saved timing of this video ends, to offer "continue from here".
    var timingResumeAt: TimeInterval? { savedTiming?.cues.last?.video }

    /// Picks up the saved timing: its taps come back and the next line is the one after its last.
    func resumeTiming() {
        guard timingTaps != nil, let saved = savedTiming, let lyrics else { return }
        timingTaps = saved.cues
        if let last = saved.cues.last(where: { !$0.isBeat }), let index = lyrics.lines.firstIndex(where: { $0.start == last.lyricTime }) {
            timingNextLine = lyrics.lines.indices.dropFirst(index + 1).first { !lyrics.lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty } ?? index
        }
        print("[Undersong] timing by hand: picked up \(saved.cues.count) saved taps")
    }

    /// About when the singing starts in the video (from its map, else the lyrics' first
    /// line), to offer skipping a long intro. Nil when it starts within 8 s.
    var timingIntroEnd: TimeInterval? {
        let first = embeddedMap?.cues.first(where: { !$0.isBeat })?.video
            ?? lyrics?.lines.first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty })?.start.map { $0 / max(0.5, timingRate) }
        guard let first, first > 8 else { return nil }
        return first
    }

    /// The line the video's map expects next after `time`, when the map agrees with the
    /// line just tapped (so it's right here): a remix's jump is then suggested by itself.
    private func mapSuggestion(after tapped: Int, at time: TimeInterval, in lyrics: Lyrics) -> Int? {
        guard let map = embeddedMap, map.recordID == lyrics.recordID, let tappedStart = lyrics.lines[tapped].start,
              let here = map.lyricTime(atVideo: time + 0.3) else { return nil }
        let tappedEnd = lyrics.lines.dropFirst(tapped + 1).first { $0.start != nil }?.start ?? tappedStart + 8
        guard here >= tappedStart - 0.5, here < tappedEnd + 0.5 else { return nil }
        guard let cue = map.cues.first(where: { $0.video > time + 0.5 }), cue.video < time + 12, !cue.isBeat else { return nil }
        return lyrics.lines.lastIndex { ($0.start ?? .infinity) <= cue.lyricTime + 0.05 && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The next tap marks this line instead (a remix jumping back to the chorus).
    func setNextTimingLine(_ index: Int) {
        guard timingTaps != nil, lyrics?.lines.indices.contains(index) == true else { return }
        timingNextLine = index
    }

    func tapLine() {
        guard timingTaps != nil, let lyrics, let next = timingNextLine, lyrics.lines.indices.contains(next),
              let start = lyrics.lines[next].start, let t = embeddedVideoTime else { return }
        timingTaps?.append(.init(video: max(0, t - Self.tapReaction * embeddedPlaybackRate), lyricTime: start))
        let following = lyrics.lines.indices.dropFirst(next + 1).first { !lyrics.lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty } ?? next
        timingNextLine = mapSuggestion(after: next, at: t, in: lyrics) ?? following
    }

    /// No singing from here (the remix's own beat).
    func tapBeat() {
        guard timingTaps != nil, let t = embeddedVideoTime else { return }
        if timingTaps?.last?.isBeat == true { return }
        timingTaps?.append(.init(video: max(0, t - Self.tapReaction * embeddedPlaybackRate), lyricTime: -1))
    }

    func undoTap() {
        guard let last = timingTaps?.popLast(), !last.isBeat, let lyrics else { return }
        timingNextLine = lyrics.lines.firstIndex { $0.start == last.lyricTime } ?? timingNextLine
    }

    func cancelTiming() {
        embeddedPlaybackRate = 1
        timingTaps = nil
        timingNextLine = nil
    }

    /// Makes the taps this video's map: used here at once, and offered to everyone (the
    /// server publishes a map once two listeners' timings agree).
    /// Returns where the timed part starts in the video, to play it back from there.
    @discardableResult
    func finishTiming() async -> TimeInterval? {
        guard let tapped = timingTaps, let video = embeddedVideo, let lyrics, let record = lyrics.recordID, let song else { cancelTiming(); return nil }
        cancelTiming()
        let taps = TimingQuality.clean(tapped)
        guard taps.filter({ !$0.isBeat }).count >= 3 else {
            print("[Undersong] timing by hand: only \(taps.count) taps, not saved")
            return nil
        }
        let rate = embeddedMap?.rate ?? videoRate(for: song)
        let map = VideoMap(recordID: record, title: song.title, artist: song.artist, rate: rate, cues: taps)
        if let data = try? JSONEncoder().encode(map) { SharedStore.defaults.set(data, forKey: Self.localMapKey(video.id)) }
        embeddedMap = map
        print("[Undersong] timing by hand: \(taps.count) taps saved for \(video.id) (LRCLIB \(record), \(String(format: "%.2f", rate))x)")
        // Random tapping never earns songs or reaches anyone else (it still plays here).
        let plausible = TimingQuality.isPlausible(taps, rate: rate)
        print("[Undersong] timing by hand: \(tapped.count - taps.count) slips cleaned, spacing like the song \(TimingQuality.plausibility(taps, rate: rate).map { "\(Int($0 * 100))%" } ?? "not judged (rearranged)")")
        let reward = usage.creditTiming(videoID: video.id, cues: taps, plausible: plausible)
        timingReward = reward
        guard plausible else { return map.cues.first?.video }
        Task {
            // Matched another listener's timing: it plays for everyone now, worth more songs.
            guard await shareVideoMap(map, id: video.id), reward.earned > 0 else { return }
            let more = usage.creditAgreement()
            if more > 0, timingReward?.lines == reward.lines { timingReward?.agreedEarned = more; timingReward?.bonusSongs = usage.bonusSongs }
        }
        return map.cues.first?.video
    }

    /// True when the server published the map (it agreed with another listener's).
    @discardableResult
    private func shareVideoMap(_ map: VideoMap, id: String) async -> Bool {
        guard settings.shareWhatWorks, let base = CloudConfig.baseURL,
              var components = URLComponents(url: base.appendingPathComponent("v1/videomap"), resolvingAgainstBaseURL: false) else { return false }
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        guard let url = components.url else { return false }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        // Two timings agreeing only count from two different phones (see the server).
        request.setValue(SharedStore.installID, forHTTPHeaderField: "X-Undersong-Install")
        request.httpBody = try? JSONEncoder().encode(map)
        let reply = try? await URLSession.shared.data(for: request)
        let status = (reply?.1 as? HTTPURLResponse)?.statusCode ?? 0
        struct Shared: Decodable { var published: Bool? }
        let published = reply.flatMap { try? JSONDecoder().decode(Shared.self, from: $0.0) }?.published ?? false
        print("[Undersong] timing by hand: shared (HTTP \(status))\(published ? ", published: it agreed with another listener's" : "")")
        return status == 200 && published
    }

    /// The video's time now in the app's own player (its last reading, carried on while it plays).
    private var embeddedVideoTime: TimeInterval? {
        guard let reading = lastPlayerTimeReading else { return nil }
        return embeddedPausedAt == nil ? reading.time + (SessionClock.now - reading.clock) * embeddedPlaybackRate : reading.time
    }

    /// The app's own player's speed: below 1 only while timing by hand (see TimingView).
    /// Slowed playback isn't the song's speed, so the clock and what's learned leave it alone.
    var embeddedPlaybackRate: Double = 1

    /// Leaves the app's own player.
    func stopWatching() {
        guard embeddedVideo != nil else { return }
        stop()
        embeddedVideo = nil
        embeddedPausedAt = nil
        embeddedMap = nil
        cancelTiming()
    }

    /// The player is at `time` (playing or not). Called several times a second.
    func embeddedPlayer(time: TimeInterval, playing: Bool) {
        guard let video = embeddedVideo, isActive else { return }
        let now = SessionClock.now
        if !playing {
            if embeddedPausedAt == nil { embeddedPausedAt = now; print("[Undersong] the app's own player paused at \(String(format: "%.1f", time)) s") }
            return
        }
        if embeddedPausedAt != nil { embeddedPausedAt = nil; print("[Undersong] the app's own player playing from \(String(format: "%.1f", time)) s") }
        lastPlayerTimeReading = (time, now)
        // Slowed for timing by hand: only the taps use the time.
        if embeddedPlaybackRate != 1 { return }
        if isRecordingTiming { timing.noteVideoClock(time, at: now) }
        // The player's time is exact to a few hundredths; its messages arrive within a few.
        let shown = (time - 0.1)...(time + 0.1)
        if let map = embeddedMap, let song, phase == .following {
            // Mapped: the map says where the lyrics are; the clock follows it (beats aside).
            medley.setBaseRate(map.rate, songKey: song.stableKey, atClock: now)
            if let t = map.lyricTime(atVideo: time) { medley.seed(songKey: song.stableKey, songTime: t, atClock: now, source: .playerTime) }
        } else if mashupMode, timelines[Self.timelineKey(video.title)] != nil { followMashupVideo(shown, seenAt: now, exact: true) }
        // The video picked here named the song: its time places the lyrics. Nothing else can
        // in this player (no sound to hear), so an unplaced song follows it even when the
        // title check is unsure (a vocals-only upload, a trimmed intro).
        if embeddedMap == nil, let song, phase == .following, isTitleSongShown || songUnplaced {
            followPlayerTime(shown, seenAt: now, song: song, from: "the player", frameDelay: 0)
        }
        #if DEBUG
        if embeddedMap == nil, phase == .following, songUnplaced, now - lastWatchUnplacedLog > 10 {
            lastWatchUnplacedLog = now
            print("[Undersong] watch: \(song?.title ?? "-") not placed yet: title song \(isTitleSongShown), remix \(isRemixVideo), stop \(playbackStop.map { "\($0)" } ?? "none"), clock unreliable \(videoClockUnreliable == lastScreenTitle)")
        }
        #endif
        if now - lastEmbeddedLog > 30 {
            lastEmbeddedLog = now
            print("[Undersong] the app's own player at \(String(format: "%.1f", time)) s")
        }
    }

    // MARK: - Pipeline

    private func wireAudio() {
        audio.addConsumer { [recognizer, transcriber, singing] buffer, time in
            recognizer.append(buffer, at: time)
            transcriber.append(buffer)
            singing.append(buffer)
        }
        // The phone's own sound, from screen reading, replaces the mic while it plays.
        audio.isSuppressed = { [appAudio] in appAudio.isFeeding || appAudio.isPaused }
        appAudio.onBuffer = { [weak self, recognizer, transcriber, singing] buffer, time in
            recognizer.appendWindowed(buffer)
            transcriber.append(buffer)
            singing.append(buffer)
            let level = AudioListener.level(of: buffer)
            Task { @MainActor in self?.heardLevel(level) }
        }
        // A clip with an ayah and other speech in it, heard again as Arabic: the ayah.
        singing.onArabic = { [weak self] heard in
            let words = heard.map { HeardWord(text: $0.text, time: $0.time + Self.cloudWordLag) }
            Task { @MainActor in
                guard let self, let index = self.quranIndex else { return }
                let recited = index.recitedWords(words)
                if !recited.isEmpty {
                    self.noteRecited(recited)
                    // Looked at now, not at the next 2 s check.
                    self.lastQuranCheck = 0
                }
            }
        }
        singing.onLanguage = { [weak self] code, probability, text in
            Task { @MainActor in self?.heardLanguage(code, probability: probability, text: text) }
        }
        singing.onArabicProbe = { [weak self] text, from, to in
            Task { @MainActor in
                guard let self else { return }
                let timed = to > from ? OnDeviceSpeechWords.spread(text, from: from + Self.cloudWordLag, to: to + Self.cloudWordLag) : []
                // Sent before UnderSong turned to following the recitation, answered after: its
                // words still place the card. (Al-Mulk's first ayah came back so, 6 s after the
                // switch, and was never shown.)
                if self.isCaptions {
                    guard self.recitationFromMusic != nil, self.quranFollow == nil, let index = self.quranIndex else { return }
                    let recited = index.recitedWords(timed)
                    if !recited.isEmpty {
                        self.noteRecited(recited)
                        self.lastQuranCheck = 0
                    }
                    return
                }
                _ = self.heardAsArabic(text, asked: true, timed: timed)
            }
        }
        singing.onWords = { [weak self] heard in
            // The online words' times run a little early: measured against LRCLIB line
            // starts on a slowed upload (0.2 to 0.35 s) and against listeners' taps (0.56 s,
            // taps come late). Moved to when the word is sung.
            let words = heard.map { HeardWord(text: $0.text, time: $0.time + Self.cloudWordLag) }
            Task { @MainActor in
                guard let self else { return }
                self.cloudWords += words
                self.cloudClips.append((words.map(\.text).joined(separator: " "), words.first?.time ?? SessionClock.now))
                self.cloudClips.removeAll { $0.time < SessionClock.now - 60 }
                self.cloudWords.removeAll { $0.time < SessionClock.now - 60 }
                // Captions: new words are checked for a recitation at the next tick, not at the
                // next 2 s check (the ayah, or the one after it, shows up to 2 s sooner).
                if self.isCaptions { self.lastQuranCheck = 0 }
                // UnderSong, no song named: a clip that came back written in Arabic is checked
                // for a recitation too, not only those asked to be heard as Arabic. ("مالك يوم
                // الدين" and "قل هو الله أحد الله الصمد" came back so; the asked ones held
                // fewer words, and neither Al-Fatiha nor Al-Ikhlas was followed.)
                // (Whisper writes Arabic with Farsi's ی and ک at times: read as Farsi letters.)
                let clipText = words.map(\.text).joined(separator: " ")
                if !self.isCaptions, self.phase != .following, [.arabic, .persian].contains(Script.detect(in: clipText)) {
                    _ = self.heardAsArabic(clipText, timed: words)
                }
                // The ta'awwudh or basmala: a recitation may be starting.
                if self.isCaptions,
                   QuranIndex.withoutOpenings(words).count <= words.count - 4 || Self.isLatinOpening(words.map(\.text).joined(separator: " ")) {
                    if self.quranFollow == nil { self.openingHeardAt = SessionClock.now } else { self.nextOpeningHeardAt = SessionClock.now }
                }
                if self.isCaptions, let index = self.quranIndex {
                    // A recited clip, or other speech (a translation between ayahs). Near a
                    // recitation, read on from the clip before: short clips cut mid-word hold a
                    // word or two each ("تبارك.", then "ك الذي بيـ"), too few to tell on their
                    // own, and Husary's al-Mulk was taken for At-Taghabun without them.
                    let firstAt = words.first?.time ?? SessionClock.now
                    let before = self.singing.recitationNearby || self.singing.recitationLikely
                        ? Array(self.cloudWords.filter { $0.time < firstAt && $0.time >= firstAt - 6 }.suffix(4)) : []
                    let recited = index.recitedWords(before + words, run: .max)
                    // Only when this clip's own words are among them (the clip before is noted
                    // once already; with it, other speech after an ayah isn't a recitation).
                    if recited.contains(where: { r in words.contains { $0.time == r.time && $0.text == r.text } }) {
                        self.noteRecited(recited)
                    } else if Self.distinctWords(words) >= 4, index.quranicShare(words) < 0.4 {
                        // Clearly other speech: not a recited clip half misheard.
                        self.otherSpeechAt.append(words.first?.time ?? SessionClock.now)
                        self.otherSpeechAt.removeAll { $0 < SessionClock.now - 120 }
                    }
                }
                await self.identifyByWords(force: true)
                // Over loud beats (remixes) the phone's own speech recognition hears little:
                // the online words are then the only ones, so they make the lines too.
                let text = words.map(\.text).joined(separator: " ")
                if Self.isMeaningful(text) {
                    self.lastCloudTextAt = SessionClock.now
                    self.lastVoiceWordAt = max(self.lastVoiceWordAt, words.last?.time ?? SessionClock.now)
                }
                // Captions: every word said, a one-word answer too ("Yes.", and "Milenios atrás"
                // was a whole first clip, lost from the transcript). The made-up ones are
                // let go before this; the three-word floor is for music's filler.
                let shows = self.isCaptions ? !TextNormalizer.tokens(text).isEmpty : Self.isMeaningful(text)
                // Captions just stopped: the replies still out are the last things said before
                // Stop was tapped, and go in the saved transcript.
                let finishing = self.isCaptions && self.phase == .idle && SessionClock.now < self.captionsFinishUntil
                if self.phase == .transcribing || finishing, !self.videoCaptionsHoldHeard,
                   shows, self.lyrics?.lines.last?.text != text {
                    if self.isCaptions { self.appendCaptions(words) } else { self.appendHeardLine(text) }
                } else {
                    self.fallBackToHeardWords(text)
                }
            }
        }
        audio.onLevel = { [weak self] level in
            Task { @MainActor in self?.heardLevel(level) }
        }
        audio.onInterruption = { [weak self] began in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                if began {
                    if !self.hearsPhoneSound { self.transcriber.stop() }
                    self.micPause = self.calls.isOnCall ? .onCall : .busy
                } else {
                    self.resumeMic()
                }
            }
        }
        recognizer.onNoMatch = {
            print("[Undersong] Shazam: no match yet")
        }
        recognizer.onMatch = { [weak self] match in
            // Note the time now, on the audio thread: the hop to the main actor adds delay.
            let clock = match.heardAt ?? SessionClock.now
            print("[Undersong] Shazam match: \(match.identity.title) at \(String(format: "%.2f", match.songTime))s\(match.heardAt != nil ? " (window)" : "")")
            Task { @MainActor in
                self?.matchHeard(at: clock)
                await self?.identified(match.identity, songTime: match.songTime, speed: match.speed, artwork: match.artworkURL, at: clock)
            }
        }
        transcriber.onPhrase = { [weak self] text, time in
            Task { @MainActor in self?.heardPhrase(text, at: time) }
        }
    }

    // MARK: Phone sound or mic

    /// Song recognition's last match, and since when the phone's sound has been the source.
    private var lastMatchAt: TimeInterval = 0
    private var phoneSoundSince: TimeInterval?
    /// The mic's turn: while the phone's sound gets no matches, the mic listens for 20 s
    /// now and then. If it matches, it stays the source for this session.
    private var micTrialUntil: TimeInterval = 0
    private var micPreferred = false
    private var micTrialPeak: Float = 0
    private var micTrialReported = true

    private func matchHeard(at clock: TimeInterval) {
        lastMatchAt = clock
        if appAudio.isYielding, !micPreferred, clock < micTrialUntil {
            micPreferred = true
            print("[Undersong] the mic recognised the song where the phone's sound didn't: keeping the mic")
        }
    }

    private func updateMicTrial(at now: TimeInterval) {
        let phoneSound = appAudio.isFlowing
        if !phoneSound { phoneSoundSince = nil } else if phoneSoundSince == nil { phoneSoundSince = now }
        // On a call the mic belongs to the call; during an ad there's nothing to match.
        let micUsable = micPause == nil && !adShowing
        let unplaced = phase == .following && songUnplaced
        // Recognition finding nothing while the phone's sound gives words isn't a sound
        // problem (a remix Shazam doesn't know): the mic would only lose those words.
        // A remix the title named and the words placed is followed by its words: the mic
        // can only take them away.
        let remixFollowed = isRemixVideo && isTitleSongShown && !songUnplaced
        let unconfirmed = phase == .following && !remixFollowed && now - lastMatchAt > 30 && now - lastVoiceWordAt > 45 && !singingMatchesCurrentSong()
        // A remix's own part (words not in the lyrics) with the song known: nothing to find.
        // Captions need no song found: the phone's own sound is all they need.
        // Nor while the phone's sound gives clear words with no song named: the mic's turn
        // left 20 s of Arabic speech without a line.
        let wordsFlowing = now - lastCloudTextAt < 20
        let stuck = !isCaptions && (((phase == .listening || (phase == .transcribing && remixReturnKey == nil)) && !wordsFlowing) || unplaced || unconfirmed)
        var yield = micUsable && phoneSound && micPreferred
        if now >= micTrialUntil, !micTrialReported {
            micTrialReported = true
            // A mic started while the app was in the background (the floating window's ▶)
            // can hear nothing at all.
            print("[Undersong] mic turn over: loudest \(String(format: "%.3f", micTrialPeak))\(micTrialPeak < 0.003 ? " (the mic heard nothing)" : "")")
        }
        if micUsable, phoneSound, !micPreferred {
            if now < micTrialUntil {
                yield = true
            } else if stuck, placedListenMap == nil, let since = phoneSoundSince, now - max(since, lastMatchAt, micTrialUntil) > 30 {
                micTrialUntil = now + 20
                micTrialPeak = 0
                micTrialReported = false
                yield = true
                print("[Undersong] no matches from the phone's sound in 30 s: trying the mic for 20 s")
            }
        }
        if appAudio.isYielding != yield { appAudio.isYielding = yield }
    }

    /// Recent recognition results, for voting (see `identified`).
    private var recentMatches: [(group: String, identity: SongIdentity, offset: TimeInterval, clock: TimeInterval)] = []
    private var lastCurrentMatchAt: TimeInterval = 0
    /// When the music last went quiet (between videos or songs), and since when it's quiet.
    private var songBoundaryAt: TimeInterval = -.infinity
    private var boundaryQuietSince: TimeInterval?
    private var loudLevel: Float = 0.05
    /// Songs whose lyrics didn't match what was sung, and when.
    private var rejectedGroups: [String: TimeInterval] = [:]

    /// A second or more of near-silence usually means one video ended and another is
    /// starting: the next song is then accepted on the first two matching guesses.
    private func heardLevel(_ value: Float) {
        level = value
        let now = SessionClock.now
        if now < micTrialUntil { micTrialPeak = max(micTrialPeak, value) }
        // How loud the music usually is here (speaker distance and volume vary a lot):
        // a pause is a real drop from that, not just a soft passage.
        if value >= 0.03 { loudLevel = loudLevel * 0.98 + value * 0.02 }
        if value < min(0.02, max(0.003, loudLevel * 0.1)) {
            if boundaryQuietSince == nil { boundaryQuietSince = now }
            // Vocals-only versions go quiet between every line: that's not a new song.
            if let since = boundaryQuietSince, now - since > (isVocalsOnly ? 12 : 3.0), songBoundaryAt < since {
                songBoundaryAt = since
                print("[Undersong] music paused: ready for a new song")
            }
        } else {
            boundaryQuietSince = nil
        }
    }

    /// The song on screen has played past its last line.
    private var songFinished: Bool {
        guard phase == .following, let lyrics, let last = lyrics.lines.last(where: { !$0.text.isEmpty })?.start,
              let t = medley.activeTracker?.lyricTime(atClock: SessionClock.now) else { return false }
        return t > last + 15
    }
    /// The likeliest song while recognition confirms it, shown as "Koi Ladki Hai?".
    private(set) var tentativeSong: SongIdentity?

    /// One song under all its names: "Koi Ladki Hai" and "Koi Ladki Hai (From "Dil To
    /// Pagal Hai")" are the same, whatever the ISRC or artist credit says.
    /// Seconds each line is held back from its published time.
    /// Published line times mark the start of the first syllable; showing the line any
    /// later reads as late (Shan's test). Kept at zero, as a single place to tune.
    static let displayDelay: TimeInterval = 0
    /// How much later a word is sung than its online transcript's time says.
    nonisolated static let cloudWordLag: TimeInterval = 0.3

    /// The group of an earlier match that is the same song under another spelling, or
    /// this one's own.
    private func matchingGroup(for identity: SongIdentity) -> String {
        let own = Self.songGroup(identity)
        if recentMatches.contains(where: { $0.group == own }) { return own }
        return recentMatches.first { Self.sameSong($0.group, own) }?.group ?? own
    }

    /// "hamko" and "humkohumisechuralo": romanised Hindi spells vowels freely, and covers
    /// often shorten the title. Same consonants, one starting the other.
    static func sameSong(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        func skeleton(_ s: String) -> String { String(s.filter { !"aeiouy ".contains($0) }) }
        let (x, y) = (skeleton(a), skeleton(b))
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        return short.count >= 3 && long.hasPrefix(short)
    }

    /// Whether a matched title is sung inside these lyrics, so recognition named a part of
    /// the song (its opening chant, a hook) rather than another song; `opens` when the
    /// lyrics start with it. Compared by consonants, as romanised Hindi spells vowels
    /// freely ("chak dum dum", "चक-दूम-दूम" → "chak doom doom"). nil: not part of it.
    static func aliasPlace(of identity: SongIdentity, in lyrics: Lyrics, current: SongIdentity) -> Bool? {
        func skeleton(_ text: String) -> String {
            let roman = Transliterator.romanize(text.replacingOccurrences(of: "-", with: " "), language: lyrics.language, style: .casual).text
            return String(TextNormalizer.normalize(roman).filter { !"aeiouy ".contains($0) })
        }
        let base = identity.title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        let cleaned = LRCLIBClient.cleanTitle(base)
        let name = skeleton(cleaned)
        guard TextNormalizer.tokens(cleaned).count >= 2, name.count >= 5 else { return nil }
        let sung = lyrics.lines.filter { !$0.text.isEmpty }
        guard let at = sung.firstIndex(where: { skeleton($0.text).contains(name) }) else { return nil }
        let opens = at < 2
        // Sung later in the song: only with a singer in common, so a phrase that happens to
        // be another song's title doesn't count.
        func names(_ s: String) -> Set<String> {
            Set(s.components(separatedBy: CharacterSet(charactersIn: ",&/;")).flatMap { $0.components(separatedBy: " feat") }
                .map { TextNormalizer.normalize($0).trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 4 })
        }
        guard opens || !names(identity.artist).isDisjoint(with: names(current.artist)) else { return nil }
        return opens
    }

    static func songGroup(_ identity: SongIdentity) -> String {
        let base = identity.title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        return TextNormalizer.normalize(LRCLIBClient.cleanTitle(base)).replacingOccurrences(of: " ", with: "")
    }

    /// The most matches of one song that agree with a single playback: their song
    /// position minus the clock stays the same, as it does when a song really plays.
    /// Mis-hearings land at random positions and don't line up.
    private func playbackChain(_ group: String) -> Int {
        let ms = recentMatches.filter { $0.group == group }
        return ms.map { a in ms.filter { abs($0.offset - a.offset) < 4 }.count }.max() ?? 0
    }
    /// The song a title (screen, Share, Safari) pointed to, and when.
    private var titleSong: (identity: SongIdentity, at: TimeInterval)?
    private var lastTitleFirstLog: TimeInterval = 0
    private var lastTitleTrustLog: TimeInterval = 0

    private var triedVersionsAt: [String: TimeInterval] = [:]

    /// Song recognition matched the current song in the last minute.
    private var recognitionConfirmsCurrent: Bool {
        guard let song else { return false }
        let group = Self.songGroup(song)
        return recentMatches.contains { $0.group == group && SessionClock.now - $0.clock < 60 }
    }
    private var lastPlaceLog: TimeInterval = 0

    /// A song with no position yet (found from a title, and recognition hasn't placed it):
    /// line the last ~25 s of heard words (Whisper's, with their own times) up with its
    /// lyrics and start the clock from where they land.
    private func placeByWords() {
        guard phase == .following, let song, let tracker = medley.activeTracker, tracker.lyrics.isSynced else { return }
        guard songUnplaced else { correctDriftByWords(song: song, tracker: tracker); return }
        let now = SessionClock.now
        let language = songLanguage ?? settings.listeningLanguages.first
        let heard = (cloudWords.filter { $0.time >= now - 25 } + transcriber.window(seconds: 15)).sorted { $0.time < $1.time }
        guard Self.distinctWords(heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }) >= 5 else { return }
        let roman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
        let aligner = LyricAligner(lyrics: tracker.lyrics)
        let rate = tracker.rate
        let best = [aligner.align(heard, rate: rate), aligner.align(roman, rate: rate), aligner.align(inLyricsScript(heard), rate: rate)].compactMap { $0 }.max { $0.confidence < $1.confidence }
        guard let best, best.matchedWords >= 5, best.confidence >= 0.55, let lyricTime = best.lyricTime else {
            if now - lastPlaceLog > 10 {
                lastPlaceLog = now
                print("[Undersong] placing \(song.title) by its words: not yet (best \(Int((best?.confidence ?? 0) * 100))%, \(best?.matchedWords ?? 0) of \(heard.count) heard words, lyrics in \(originalScript.rawValue))")
            }
            return
        }
        let fits = LyricAligner.occurrences(of: best, in: tracker.lyrics)
        let places = fits.count
        placementUnsure = places > 1 || best.rivalShare >= 0.7
        print("[Undersong] placed \(song.title) by its words at \(String(format: "%.1f", lyricTime)) s, \(String(format: "%.1f", now - best.heardAt)) s ago (\(Int(best.confidence * 100))%, \(best.matchedWords) words\(places > 1 ? ", fits \(places) places: unsure" : ""))")
        // At the moment the words were sung: the clock carries it on at the version's speed
        // (a slowed upload moves less than a second of song per second).
        medley.seed(songKey: song.stableKey, songTime: lyricTime, atClock: best.heardAt, source: best.exactTime ? .lineStart : .words)
        noteHeard(lyricTime: lyricTime, at: best.heardAt, weight: best.rivalShare >= 0.5 ? 0.5 : 1, places: fits)
    }

    /// Showing what's sung in a remix's own part: once the words online line up with the
    /// song's lyrics again, back to them, placed by those words. (The phone's recogniser
    /// hears little over a remix's beat, so the usual check may never see it.)
    private func returnFromRemixPart() {
        guard phase == .transcribing, let key = remixReturnKey, let tracker = medley.trackers[key], tracker.lyrics.isSynced else { return }
        let now = SessionClock.now
        let language = songLanguage ?? settings.listeningLanguages.first
        let heard = cloudWords.filter { $0.time >= now - 15 }
        guard heard.count >= 6 else { return }
        let roman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
        let aligner = LyricAligner(lyrics: tracker.lyrics)
        let rate = tracker.rate
        guard let best = [aligner.align(heard, rate: rate), aligner.align(roman, rate: rate), aligner.align(inLyricsScript(heard), rate: rate)]
                .compactMap({ $0 }).max(by: { $0.confidence < $1.confidence }),
              best.matchedWords >= 6, best.confidence >= 0.65, let lyricTime = best.lyricTime else { return }
        let clockSays = tracker.lyricTime(atClock: best.heardAt)
        let at = clockSays.flatMap { LyricAligner.nearestOccurrence(of: best, in: tracker.lyrics, near: $0, aheadOnly: true) } ?? lyricTime
        print("[Undersong] remix: the words online are \(song?.title ?? "the song")'s lyrics again (\(Int(best.confidence * 100))%, \(best.matchedWords) words): back to them")
        remixReturnKey = nil
        showSong(key, note: false)
        syncNote = nil
        placementUnsure = LyricAligner.occurrences(of: best, in: tracker.lyrics).count > 1 || best.rivalShare >= 0.7
        medley.seed(songKey: key, songTime: at, atClock: best.heardAt, source: best.exactTime ? .lineStart : .words)
        noteHeard(lyricTime: at, at: best.heardAt, places: LyricAligner.occurrences(of: best, in: tracker.lyrics))
    }

    /// Whether recognition's song fits the words being sung clearly better than the song
    /// showing: only then may it replace a song the title named. A name with no lyrics
    /// anywhere (a DJ track) never does. Its lyrics are looked up the first time it's asked.
    private func fitsSingingBetter(_ identity: SongIdentity) -> Bool {
        let group = matchingGroup(for: identity)
        guard let looked = candidateLyrics[group] else {
            if candidateLookups.insert(group).inserted {
                Task { [weak self] in
                    guard let self else { return }
                    let found = await self.lyricsFinder.find(identity)?.lyrics
                    if self.candidateLyrics[group] == nil { self.candidateLyrics[group] = .some(found) }
                }
            }
            return false
        }
        guard let theirs = looked else { return false }
        let now = SessionClock.now
        let heard = cloudWords.filter { $0.time >= now - 25 }
        guard heard.count >= 6 else { return false }
        let language = songLanguage ?? settings.listeningLanguages.first
        let roman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
        func fit(_ lyrics: Lyrics) -> Double {
            let aligner = LyricAligner(lyrics: lyrics)
            return [aligner.align(roman), aligner.align(heard)].compactMap { $0?.confidence }.max() ?? 0
        }
        let mine = lyrics.map(fit) ?? 0, other = fit(theirs)
        let better = other >= 0.5 && other >= mine + 0.15
        if better { print("[Undersong] \(identity.title) fits the singing better than the title's song (\(Int(other * 100))% vs \(Int(mine * 100))%)") }
        return better
    }
    private var candidateLookups: Set<String> = []

    // MARK: Wrong song?

    /// Other songs this could be, for the card's "Wrong song?" menu: the title on screen,
    /// and what recognition heard lately. The song showing is left out.
    var alternativeSongs: [SongIdentity] {
        var out: [SongIdentity] = []
        let now = SessionClock.now
        let shown = song.map(Self.songGroup)
        // Not the song shown under another name, and not one whose words were found not to
        // fit what's sung.
        func add(_ identity: SongIdentity) {
            let group = Self.songGroup(identity)
            guard identity.stableKey != song?.stableKey, group != shown,
                  rejectedGroups[group].map({ now - $0 >= 300 }) ?? true,
                  !out.contains(where: { $0.stableKey == identity.stableKey }) else { return }
            out.append(identity)
        }
        if let title = lastScreenTitle, Self.looksLikeSongTitle(title) {
            MediaTitleParser.parse(title).candidates.prefix(2).forEach(add)
        }
        if let titleSong { add(titleSong.identity) }
        // Recognition's guesses only when heard playing (two matches that agree), not a
        // one-off look-alike.
        for match in recentMatches.reversed() where !looksForeign(match.identity) && playbackChain(match.group) >= 2 { add(match.identity) }
        return Array(out.prefix(4))
    }

    /// The listener picked the song: show its lyrics (or translate what's sung if none),
    /// and don't let recognition bring the wrong one back for a while.
    // MARK: Rating a song

    /// The song that just finished, for a thumbs up or down on the Listen screen.
    private(set) var songToRate: SongToRate?
    /// Songs rated or offered this session: each is asked about once.
    private var offeredRatings: Set<String> = []

    // MARK: Scorecard (one line per play, for the test logs)

    /// The numbers that say how a play went: how fast the lyrics came, whether they were
    /// showing while someone sang, and how often the timing had to be fixed.
    private struct Scorecard {
        var since: TimeInterval
        var lyricsAfter: TimeInterval?
        var source: String?
        var singing: TimeInterval = 0
        var singingWithLine: TimeInterval = 0
        var syncFixes = 0
        var nudges = 0
        var snapped = 0
        var unclear = 0
        var heardShown = 0
        /// Seconds from the lyrics showing to their first position (recognition, the words or the video's clock).
        var placedAfter: TimeInterval?
    }
    private var score = Scorecard(since: 0)
    private var lastScoreTick: TimeInterval = 0
    private var songStartedKeyForScore: String?

    private func scoreTick(at now: TimeInterval) {
        let dt = min(2, now - lastScoreTick)
        lastScoreTick = now
        if score.placedAfter == nil, phase == .following, !songUnplaced, let since = shownSince { score.placedAfter = now - since }
        guard dt > 0, playbackStop == nil, phase == .following || phase == .transcribing, voiceHeardRecently(at: now) else { return }
        score.singing += dt
        if currentLine.map({ !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) == true { score.singingWithLine += dt }
    }

    /// "scorecard: …", once a song ends or gives way to another.
    private var scoredKeys: Set<String> = []

    private func logScorecard() {
        guard let song, score.lyricsAfter != nil, scoredKeys.insert(song.stableKey + "|" + (lastScreenTitle ?? "")).inserted else { return }
        let covered = score.singing > 5 ? "\(Int(score.singingWithLine / score.singing * 100))%" : "-"
        let key = song.stableKey
        let target = settings.targetLanguage
        print("[Undersong] scorecard: video=\(lastScreenTitle.map { String($0.prefix(80)) } ?? "-") song=\(song.title) / \(song.artist)"
              + " language=\(songLanguage?.rawValue ?? "?") script=\(lyrics?.script.rawValue ?? "?") to=\(target)"
              + " source=\(score.source ?? "-") record=\(lyrics?.recordID.map(String.init) ?? "-") synced=\(lyrics?.isSynced == true)"
              + " lyricsAfter=\(score.lyricsAfter.map { String(format: "%.1f", $0) } ?? "-")s remix=\(isRemixVideo) mashup=\(mashupMode)"
              + " singingCovered=\(covered) syncFixes=\(score.syncFixes) nudges=\(score.nudges) nudge=\(String(format: "%+.1f", settings.syncNudge(for: key)))"
              + " placedAfter=\(score.placedAfter.map { String(format: "%.1f", $0) } ?? "-")s online=\(settings.recogniseSingingOnline)"
              + " heardShown=\(score.heardShown) snapped=\(score.snapped) unclear=\(score.unclear)"
              + " translator=\(songEngines[key].map { "\($0)" } ?? "-") screenReading=\(isScreenReading)"
              + " rate=\(medley.trackers[key].map { String(format: "%.3f/%.3f", $0.rate, $0.baseRate) } ?? "-")"
              + " readings=\(medley.trackers[key]?.songClock.readings.count ?? 0)")
    }

    /// Asks how the lyrics were once a song has been shown a while and then ends (it
    /// played out, the next video came on, or listening stopped).
    private func offerRating() {
        logScorecard()
        guard let song, let started = songStartedAt, SessionClock.now - started > 30, lyrics?.lines.isEmpty == false else { return }
        let key = mashupMode ? "mashup:" + (mashupName ?? lastScreenTitle ?? song.stableKey) : song.stableKey
        guard offeredRatings.insert(key).inserted else { return }
        songToRate = SongToRate(identity: song, videoTitle: mashupMode ? (mashupName ?? lastScreenTitle) : lastScreenTitle,
                                source: lyricsCredit, recordID: lyrics?.recordID, mashup: mashupMode, timing: timingToShare())
        if songToRate?.timing != nil { print("[Undersong] share timing: this remix's timing can be shared") }
        print("[Undersong] feedback: asking about \(song.title)")
    }

    func dismissRating(_ which: SongToRate? = nil) {
        if which == nil || songToRate?.id == which?.id { songToRate = nil }
    }

    /// Sends the listener's verdict (no audio or lyrics, just the song, the video's title,
    /// which copy was shown, and what went wrong). A thumbs down for the wrong song or
    /// lyrics also makes this phone and the shared memory forget that pick for the video.
    func rateSong(_ rated: SongToRate, good: Bool, issues: [FeedbackIssue], note: String?) {
        print("[Undersong] feedback: \(good ? "👍" : "👎") \(rated.identity.title)\(issues.isEmpty ? "" : " " + issues.map(\.rawValue).joined(separator: ","))\(note == nil ? "" : " + note")")
        let memoryKey = rated.videoTitle.flatMap(SongMemoryStore.videoKey)
        if !good, issues.contains(.wrongSong) || issues.contains(.wrongLyrics), let memoryKey {
            memory.forget(memoryKey)
            print("[Undersong] feedback: forgot what was remembered for \(rated.videoTitle ?? "")")
        }
        var log = SharedStore.defaults.array(forKey: "songFeedback.v1") as? [[String: Any]] ?? []
        var item: [String: Any] = ["at": Date().timeIntervalSince1970, "rating": good ? "up" : "down", "title": rated.identity.title,
                                   "artist": rated.identity.artist, "issues": issues.map(\.rawValue)]
        if let note { item["note"] = String(note.prefix(500)) }
        if let video = rated.videoTitle { item["video"] = video }
        log.append(item)
        SharedStore.defaults.set(Array(log.suffix(100)), forKey: "songFeedback.v1")
        guard let base = CloudConfig.baseURL else { return }
        var songBody: [String: Any] = ["title": rated.identity.title, "artist": rated.identity.artist]
        if let id = rated.recordID { songBody["recordID"] = id }
        if let source = rated.source { songBody["source"] = source }
        var body: [String: Any] = [
            "rating": good ? "up" : "down",
            "issues": issues.map(\.rawValue) + (note == nil ? [] : ["other"]),
            "song": songBody,
            "mashup": rated.mashup,
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        ]
        if let note { body["note"] = String(note.prefix(500)) }
        if let video = rated.videoTitle { body["videoTitle"] = video }
        if let memoryKey { body["memoryKey"] = memoryKey }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var request = URLRequest(url: base.appendingPathComponent("v1/feedback"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = CloudConfig.token { request.setValue(token, forHTTPHeaderField: "X-Undersong-Token") }
        request.httpBody = data
        Task.detached {
            let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            print("[Undersong] feedback: sent (HTTP \(status))")
        }
    }

    func choose(_ identity: SongIdentity) async {
        let now = SessionClock.now
        print("[Undersong] the listener chose \(identity.title) / \(identity.artist)")
        if let wrong = song { rejectedGroups[Self.songGroup(wrong)] = now }
        pendingVerification = nil
        tentativeSong = nil
        medley = MedleyTracker()
        songLyrics = [:]
        songIdentities = [:]
        song = identity
        songStartedAt = now
        titleSong = (identity, now)
        verifiedGroups.insert(Self.songGroup(identity))
        phase = .loadingLyrics
        if let found = await lyricsFinder.find(identity), song?.stableKey == identity.stableKey {
            await present(found.lyrics, for: identity, sourceName: found.sourceName)
        } else if song?.stableKey == identity.stableKey {
            beginTranscribing()
        }
    }

    /// The listener wants what's sung translated instead of these lyrics.
    func translateWhatsSung() {
        print("[Undersong] the listener asked to translate what's sung")
        if let shown = song { rejectedGroups[Self.songGroup(shown)] = SessionClock.now }
        if song == nil { song = SongIdentity(title: lastScreenTitle ?? "Song heard", artist: "Unknown artist") }
        remixReturnKey = nil
        beginTranscribing()
    }

    private var lastDriftFix: TimeInterval = 0
    private var lastDriftSkipLog: TimeInterval = 0
    /// Test builds: why the words didn't check the timing (at most every 10 s).
    private func driftCheckSkipped(_ why: @autoclosure () -> String) {
        #if DEBUG
        let now = SessionClock.now
        guard now - lastDriftSkipLog > 10 else { return }
        lastDriftSkipLog = now
        print("[Undersong] sync check skipped: \(why())")
        #endif
    }
    private var pendingJump: (songTime: TimeInterval, at: TimeInterval, heardAt: TimeInterval)?
    /// The place showing rests on little: words that fit more than one place (a hook sung
    /// several times), or a remix's beat break, after which the remix may have cut ahead.
    /// The next strong reading that fits only one place is then taken at once.
    private var placementUnsure = false

    /// Once placed, the sung words keep the lyrics in time: where they put the song versus
    /// where the clock does. A clear, confident difference (the video's clock drifting, a
    /// remix stretching a part, a wrong first placing) moves the lyrics to the singing.
    /// Recognition's own match, when fresh, is more exact and wins.
    private func correctDriftByWords(song: SongIdentity, tracker: LyricsTracker) {
        let now = SessionClock.now
        guard now - lastDriftFix > 6 else { return }
        guard now - lastCurrentMatchAt > 15, playbackStop == nil else {
            driftCheckSkipped("recognition matched \(Int(now - lastCurrentMatchAt)) s ago, stop \(playbackStop.map { "\($0)" } ?? "none")")
            return
        }
        let language = songLanguage ?? settings.listeningLanguages.first
        // Whisper's words only: they carry their own times (the phone's recogniser lags).
        let heard = cloudWords.filter { $0.time >= now - 20 }
        guard heard.count >= 6 else {
            driftCheckSkipped("\(heard.count) words heard online in 20 s (clips \(singing.isWanted ? "on" : "off"))")
            return
        }
        let roman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
        let aligner = LyricAligner(lyrics: tracker.lyrics)
        // A chorus sung again matches each of its places: prefer the one near the line showing.
        let near = tracker.position(atClock: now)?.lineIndex
        let rate = tracker.rate
        guard let best = [aligner.align(heard, near: near, rate: rate), aligner.align(roman, near: near, rate: rate), aligner.align(inLyricsScript(heard), near: near, rate: rate)]
                .compactMap({ $0 }).max(by: { $0.confidence < $1.confidence }),
              best.matchedWords >= 6, best.confidence >= 0.65, let matchedAt = best.lyricTime,
              let clockSays = tracker.lyricTime(atClock: best.heardAt) else {
            driftCheckSkipped("the words didn't line up with the lyrics")
            return
        }
        // Held for a remix's beat: words from before it say nothing new; words after it
        // mean the singing is back, and they place it (no made-up hold on top).
        if let since = remixVoiceBreakAt {
            guard best.heardAt > since else {
                driftCheckSkipped("held for the remix's beat")
                return
            }
            remixVoiceBreakAt = nil
            remixHeldFrom = nil
            heldAt = nil
            placementUnsure = true
        }
        // A hook sung again and again matches each of its places: take the one nearest
        // where the clock (at its speed) puts the song. A remix cuts verses out, so it only
        // ever skips ahead: of a remix's places, the nearest not behind the clock.
        let remix = isRemixVideo && placedListenMap == nil && embeddedMap == nil
        let places = LyricAligner.occurrences(of: best, in: tracker.lyrics)
        let sungAt = LyricAligner.nearestOccurrence(of: best, in: tracker.lyrics, near: clockSays, aheadOnly: remix) ?? matchedAt
        if abs(sungAt - matchedAt) > 1 {
            print("[Undersong] sync: the words fit \(Int(matchedAt)) s and \(Int(sungAt)) s in the lyrics (a repeated part): taking \(Int(sungAt)) s, nearer the clock")
        }
        let drift = sungAt - clockSays
        #if DEBUG
        if SimulatedPlay.isOn {
            // Every reading, in the test sound's time, to measure the words' own error.
            print("[Undersong] sync reading: song \(String(format: "%.2f", sungAt)) heard \(String(format: "%.2f", SimulatedPlay.elapsed - (now - best.heardAt))) s drift \(String(format: "%+.2f", drift)) words \(best.matchedWords) rival \(String(format: "%.2f", best.rivalShare)) exact \(best.exactTime)")
        }
        #endif
        // Words that fit one place only, clearly heard: they say where the song is.
        let unique = places.count == 1 && best.rivalShare < 0.5 && best.matchedWords >= 8 && best.confidence >= 0.75
        guard abs(drift) > 0.6 else {
            // In time: still a reading, so the clock sees the version's speed over time.
            pendingJump = nil
            if unique { placementUnsure = false }
            lastDriftFix = now
            medley.seed(songKey: song.stableKey, songTime: sungAt, atClock: best.heardAt, source: best.exactTime ? .lineStart : .words)
            // Words that fit elsewhere too, but carry on just where the clock has the song:
            // the song's own flow says which place it is, so it's a full reading.
            noteHeard(lyricTime: sungAt, at: best.heardAt, weight: 1)
            return
        }
        // A chorus sung again matches each of its places in the lyrics: a big jump is only
        // taken when the next check puts the song in the same place.
        let impliedNow = sungAt + (now - best.heardAt) * tracker.rate
        // Unless they fit one place only and the place showing is unsure, or a remix has
        // cut ahead (it never cuts back: back is a chorus matched at an earlier place).
        // Singing heard where the lyrics have a break: the remix cut ahead past it.
        let singingInBreak = remix && isMusicBreak && voiceHeardRecently(at: now)
        let takeAtOnce = (unique && (placementUnsure || (remix && drift > 0))) || (singingInBreak && drift > 0 && places.count <= 2 && best.rivalShare < 0.5 && best.matchedWords >= 8)
        if abs(drift) > 15, !takeAtOnce {
            // A second check is new singing (4 s or more after the first's last word), not
            // the same clip's words read again.
            if let pending = pendingJump, now - pending.at < 25, best.heardAt - pending.heardAt >= 4,
               abs((pending.songTime + (now - pending.at) * tracker.rate) - impliedNow) < 3 {
                pendingJump = nil
            } else {
                if let pending = pendingJump, now - pending.at < 25, best.heardAt - pending.heardAt < 4 { return }
                pendingJump = (impliedNow, now, best.heardAt)
                print("[Undersong] sync: the words put \(song.title) \(Int(drift)) s away: waiting for a second check (a repeated chorus?)")
                // Not a reading for the video's map until confirmed: one stray match that
                // happens to agree with any other vote would place the video there.
                return
            }
        }
        lastDriftFix = now
        pendingJump = nil
        if unique { placementUnsure = false } else if places.count > 1 || best.rivalShare >= 0.7 { placementUnsure = true }
        print("[Undersong] sync: source=words error \(String(format: "%+.2f", drift)) s (\(Int(best.confidence * 100))%, \(best.matchedWords) words\(places.count > 1 ? ", fits \(places.count) places" : unique ? ", one place" : "")\(best.rivalShare >= 0.5 ? ", fits elsewhere \(Int(best.rivalShare * 100))%" : "")\(takeAtOnce && abs(drift) > 15 ? (singingInBreak ? ", taken at once: singing in a break" : ", taken at once") : "")): moving the lyrics to the singing")
        score.syncFixes += 1
        medley.seed(songKey: song.stableKey, songTime: sungAt, atClock: best.heardAt, source: best.exactTime ? .lineStart : .words)
        if abs(drift) <= 15 || unique || !takeAtOnce {
            noteHeard(lyricTime: sungAt, at: best.heardAt, weight: best.rivalShare >= 0.5 ? 0.5 : 1, places: places)
        }
    }

    /// Looks for the LRCLIB record with this title whose lyrics match the singing, and
    /// switches to it (same song, the right version's words and timing).
    private func tryOtherVersions(of current: SongIdentity) async {
        let key = current.stableKey
        let now = SessionClock.now
        guard now - (triedVersionsAt[key] ?? -1000) > 45 else { return }
        triedVersionsAt[key] = now
        let language = songLanguage ?? settings.listeningLanguages.first
        let heard = cloudWords.filter { $0.time >= now - 25 } + transcriber.window(seconds: 15)
        let roman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
        guard let found = await lyricsFinder.check(title: current.title, heard: [roman, heard]),
              song?.stableKey == key else {
            print("[Undersong] no other version of \(current.title) matches the singing")
            return
        }
        // Copies of the same lyrics differ by a few words: switch only for a clearly better fit.
        if let lyrics = songLyrics[key] {
            let aligner = LyricAligner(lyrics: lyrics)
            let mine = [aligner.align(roman), aligner.align(heard)].compactMap { $0?.confidence }.max() ?? 0
            guard found.confidence >= mine + 0.1 else {
                print("[Undersong] \(current.title): this version fits as well (\(Int(mine * 100))% vs \(Int(found.confidence * 100))%), keeping it")
                return
            }
        }
        print("[Undersong] the singing matches another copy of the lyrics: \(found.identity.title) / \(found.identity.artist), \(Int(found.confidence * 100))%")
        // Same song, better words: keep its identity and where we are (recognition's timing),
        // and replace the saved copy.
        let at = medley.activeTracker?.lyricTime(atClock: SessionClock.now)
        medley = MedleyTracker()
        songLyrics = [:]
        await present(found.lyrics, for: current, songTime: at, sourceName: "LRCLIB (matched the singing)")
    }

    /// The current song came from a title that's recent or still on screen.
    private var isTitleSongShown: Bool {
        guard let titleSong, let song, song.stableKey == titleSong.identity.stableKey else { return false }
        if SessionClock.now - titleSong.at < 90 { return true }
        guard isScreenReading, let onScreen = lastScreenTitle else { return false }
        let t = TextNormalizer.normalize(LRCLIBClient.cleanTitle(song.title))
        return !t.isEmpty && TextNormalizer.normalize(onScreen).contains(t)
    }

    /// A recording of the Quran recognition names by the surah alone ("Al-Mulk" by "Mechari
    /// Ben Rached Affassi"): a surah's name, by a reciter or called a recitation. Its lyrics
    /// online can't be trusted (the copy found for that one was al-Waqi'ah, another
    /// reciter's), so it's followed by the Quran's own text. Not a song by A. R. Rahman.
    static func isRecitationTrack(_ identity: SongIdentity) -> Bool {
        guard !SurahNames.named(in: "surah \(identity.title)").isEmpty else { return false }
        let words = SurahNames.latinTokens(identity.title + " " + identity.artist)
        let joined = words.joined(separator: " ")
        return reciterWords.contains { $0.contains(" ") ? joined.contains($0) : words.contains($0) }
    }

    /// Reciters' names as recognition spells them, and words that call a track a recitation.
    static let reciterWords = ["afasy", "alafasy", "affassi", "efasy", "afassy", "sudais", "soudais", "husary", "hussary", "hosary",
                               "husari", "minshawi", "menshawi", "minshawy", "abdul basit", "abdulbasit", "abd al basit", "abdelbasset",
                               "ghamdi", "shuraim", "shuraym", "muaiqly", "muaiqli", "maiqli", "dosari", "dossari", "ajmi", "ajamy",
                               "shatri", "rifai", "qatami", "katami", "jibreel", "baleela", "abkar", "hudhaify", "huthaify", "tablawi",
                               "basfar", "luhaidan", "juhany", "juhani", "matrood", "matroud", "quran", "koran", "coran", "tilawat",
                               "tilawah", "recitation", "qari"]

    /// Sounds singers fill with, not words that name a song.
    static let fillerWords: Set<String> = ["la", "na", "ha", "haa", "aa", "oh", "o", "hmm", "hm", "mm", "ooh", "yeah", "hey", "ho", "re",
                                           "ra", "da", "ta", "tu", "ru", "jhal", "hua", "huaa"]

    /// How many different real words were heard (in English letters), filler aside.
    static func distinctWords(_ words: [HeardWord]) -> Int {
        Set(words.flatMap { TextNormalizer.tokens($0.text) }.filter { $0.count >= 2 && !fillerWords.contains($0) }).count
    }

    private func conflictsWithTitle(_ identity: SongIdentity, title: SongIdentity? = nil) -> Bool {
        guard let titleIdentity = title ?? titleSong.flatMap({ SessionClock.now - $0.at < 600 ? $0.identity : nil }) else { return false }
        let a = TextNormalizer.normalize(LRCLIBClient.cleanTitle(titleIdentity.title))
        let b = TextNormalizer.normalize(LRCLIBClient.cleanTitle(identity.title))
        return !(a.contains(b) || b.contains(a)) && TextNormalizer.similarity(a, b) < 0.6
    }

    /// Songs whose timed copy was already looked for after recognition placed untimed lyrics.
    private var timedCopyTried = Set<String>()

    private func identified(_ identity: SongIdentity, songTime rawSongTime: TimeInterval, speed: Double, artwork: URL?, at clock: TimeInterval, viaMic: Bool = true) async {
        guard !isCaptions else { return }
        // A recitation Shazam knows ("Surah Al-Mulk", Mishary Alafasy): followed ayah by
        // ayah, its surah from the name.
        if QuranLibrary.isAvailable, !SurahNames.named(in: identity.title).isEmpty || Self.isRecitationTrack(identity) {
            recognisedRecitationTitle = identity.title
            titledSurahs = nil
            // The basmala heard in the last 25 s, and the name is of one surah (not At-Tawbah,
            // which has none): the reciter is at its first ayah.
            let named = SurahNames.namedInRecitation(identity.title)
            var startsAt: (surah: Int, at: TimeInterval)?
            if named.count == 1, let surah = named.first, surah != 9, let basmala = basmalaHeard, SessionClock.now - basmala.at < 25 {
                startsAt = (surah, basmala.end)
            }
            followRecitation(because: "Shazam named \(identity.title)", title: identity.title, startsAt: startsAt)
            return
        }
        if viaMic, adShowing || SessionClock.now - adSeenAt < 6 {
            print("[Undersong] ignoring \(identity.title): an ad is (or just was) playing")
            return
        }
        let key = identity.stableKey
        let now = SessionClock.now
        // Where the song is *now*: it kept playing since the match, and the sound took a
        // moment to reach us (the mic's input latency, or screen reading's delivery).
        let songTime = rawSongTime + (now - clock) + (viaMic ? soundLatency : 0)
        print("[Undersong] identified \(identity.title) key=\(key) current=\(song?.stableKey ?? "none") phase=\(phase)")
        // Shazam keeps matching while we listen; the same song just refines the timing.
        // Shazam sometimes knows the mashup video itself ("90s Love Mashup"). That has no
        // lyrics of its own: switch to mashup mode and keep naming each part instead.
        if MediaTitleParser.mashupWords.contains(where: identity.title.lowercased().contains) {
            // The video on screen is one song (a remix of it shares a mashup's parts): a
            // recognised mashup track doesn't make it a mashup. Only its own title can.
            if !mashupMode, isScreenReading, let onScreen = lastScreenTitle, Self.looksLikeSongTitle(onScreen),
               !MediaTitleParser.mashupWords.contains(where: onScreen.lowercased().contains), !MediaTitleParser.parse(onScreen).isMashup {
                if now - lastTitleFirstLog > 15 {
                    lastTitleFirstLog = now
                    print("[Undersong] match \(identity.title): a mashup track, but the video on screen is one song: ignored")
                }
                return
            }
            if !mashupMode { print("[Undersong] mashup mode: \(identity.title)") }
            mashupMode = true
            recognizer.shortWindows = true
            mashupName = identity.title
            // Where in the mashup video we are: with its song list, that names the song.
            heardMashup(identity, songTime: songTime, at: now)
            let parsed = MediaTitleParser.parse(identity.title)
            if parsed.isMashup, songLyrics.isEmpty { Task { await useTitle(identity.title) } }
            syncNote = "Mashup detected: naming each song as it plays"
            return
        }
        let group = matchingGroup(for: identity)
        if viaMic, let rejectedAt = rejectedGroups[group], now - rejectedAt < 300 {
            print("[Undersong] match \(identity.title): ignored, its lyrics didn't match the singing")
            return
        }
        // Recognition names a part of the song on screen as its own track: the film
        // version of Koi Ladki Hai opens with the "Chak Dum Dum" chant, which Shazam
        // knows separately. That's the same song, not a rival.
        if viaMic, let song, song.stableKey != key, Self.songGroup(song) != group, let lyrics,
           let opens = Self.aliasPlace(of: identity, in: lyrics, current: song) {
            lastCurrentMatchAt = now
            tentativeSong = nil
            // Its timeline is the version's only when these lyrics start with it.
            if opens {
                let error = medley.seed(songKey: song.stableKey, songTime: songTime, atClock: now) ?? 0
                print("[Undersong] \(identity.title) is how \(song.title) opens: following it, error \(String(format: "%+.2f", error))")
            } else {
                print("[Undersong] \(identity.title) is part of \(song.title): counted as hearing it")
            }
            return
        }
        if viaMic {
            recentMatches.append((group, identity, songTime - now, now))
            recentMatches.removeAll { $0.clock < now - 90 }
        }
        if let song, song.stableKey == key || Self.songGroup(song) == group {
            lastCurrentMatchAt = now
            tentativeSong = nil
            // The lyrics showing have no timing, but recognition knows the recording and where
            // in it we are: find its timed copy and start right there.
            if let shown = lyrics, !shown.isSynced, !shown.lines.isEmpty, settings.useCommunityLyrics,
               timedCopyTried.insert(group).inserted {
                let shownKey = song.stableKey
                Task { [weak self] in
                    guard let self, let timed = await self.fetchCommunityLyrics(identity), timed.isSynced,
                          self.song?.stableKey == shownKey, self.lyrics?.isSynced == false else { return }
                    print("[Undersong] \(identity.title): recognition found a timed copy for the untimed lyrics, following it")
                    await self.present(timed, for: song, songTime: songTime + (SessionClock.now - now), sourceName: self.lastFoundSourceName)
                }
            }
            let error = medley.seed(songKey: song.stableKey, songTime: songTime, atClock: now) ?? 0
            noteHeard(lyricTime: songTime + medley.versionOffset(songKey: song.stableKey), at: now, weight: 0.8, fromWords: false)
            print("[Undersong] sync offset \(String(format: "%.2f", medley.versionOffset(songKey: song.stableKey) + syncNudge)) error \(String(format: "%+.2f", error))")
            // Recognition puts the song far from where the video's clock did: this video's
            // timeline isn't the lyrics' (a remix, a longer intro). Stop following its clock.
            // Twice, about the same amount: once could be a skip the bar hadn't shown yet.
            if abs(error) > 5, now - lastPlayerSeed < 30, let title = lastScreenTitle, videoClockUnreliable != title {
                if let before = clockDisagreement, now - before.at < 45, abs(before.error - error) < 2.5, now - lastPlayerJumpAt > 8 {
                    videoClockUnreliable = title
                    print("[Undersong] the video's clock is \(Int(abs(error))) s off the song's: following the singing instead")
                } else {
                    print("[Undersong] the video's clock is \(Int(abs(error))) s off the song's: checking again")
                }
                clockDisagreement = (error, now)
            }
            return
        }
        // The title on screen comes first: while it's being looked up, or once its song is
        // showing, recognition naming another song is ignored (a remix's beat, a library
        // loop). Only when the singing has shown the title's lyrics are wrong does it count.
        // (Not in a mashup: there recognition names each part as it comes.)
        if viaMic, !mashupMode, isScreenReading, let onScreen = lastScreenTitle, Self.looksLikeSongTitle(onScreen),
           !MediaTitleParser.mashupWords.contains(where: onScreen.lowercased().contains),
           isResolvingTitle || (isTitleSongShown && conflictsWithTitle(identity) && !fitsSingingBetter(identity)) {
            if now - lastTitleFirstLog > 15 {
                lastTitleFirstLog = now
                print("[Undersong] match \(identity.title): ignored, the title on screen names the song")
            }
            return
        }
        // Song recognition sometimes mis-hears a song (a cover, a similar beat) for a few
        // seconds. Only switch when it agrees with itself: the same song again, at a
        // position that moved on with the clock. When the screen or a share named the
        // song, a disagreeing match needs even more confirmation.
        if viaMic {
            // Two matches that line up start a song; replacing one that's playing takes
            // three, and none while the current song itself was heard in the last 25 s.
            // After a pause in the music, or once the song has ended, a new song is
            // expected: accept it as quickly as a first song.
            let newSongLikely = now - songBoundaryAt < 40 && lastCurrentMatchAt < songBoundaryAt || songFinished || playbackStop == .ended
            let noRealSong = song == nil || phase == .transcribing
            var needed = noRealSong || newSongLikely || mashupMode ? 2 : 3
            if conflictsWithTitle(identity) { needed += 1 }
            // While nothing real is showing, another song recognition also heard recently
            // means it isn't sure yet: wait for one more match. The same for a title that
            // looks foreign to what this listener plays (a Spanish song in a Hindi session).
            if noRealSong, recentMatches.contains(where: { $0.group != group && now - $0.clock < 30 }) { needed += 1 }
            if looksForeign(identity) { needed += 1 }
            // Count only matches since the pause, so the old song's guesses don't linger.
            if newSongLikely { recentMatches.removeAll { $0.clock < songBoundaryAt && $0.group != group } }
            let chain = playbackChain(group)
            // Mashup parts are short: don't hold on to the last song.
            let currentStillHeard = !noRealSong && !newSongLikely && !mashupMode && now - lastCurrentMatchAt < 25
            if noRealSong {
                // Don't show a guess that looks unlikely for this listener (an English rap
                // track while a Hindi song plays): say "Checking the song…" instead.
                // Nor one already found to have no lyrics anywhere (a library beat), or turned down.
                let plausible = recentMatches.filter { m in
                    !looksForeign(m.identity) && rejectedGroups[m.group].map { now - $0 >= 300 } ?? true
                        && !(candidateLyrics[m.group].map { $0 == nil } ?? false)
                }
                let leader = Set(plausible.map(\.group)).max { playbackChain($0) < playbackChain($1) }
                // Only a song heard twice in step with the clock: matches that jump around the
                // song ("Barz" at 12 s, then 17 s, then 5 s) are recognition guessing.
                var guess: SongIdentity?
                if let leader, playbackChain(leader) >= 2 {
                    guess = plausible.last { $0.group == leader }?.identity
                }
                tentativeSong = guess
            }
            // Mashups and remixes cut a song up, so its matches don't stay in step. The same
            // song heard again and again, far more than anything else, is real anyway.
            let hits = recentMatches.filter { $0.group == group }.count
            let rivalHits = Dictionary(grouping: recentMatches.filter { $0.group != group }, by: \.group).values.map(\.count).max() ?? 0
            // Remixes stretch and loop a song too: after 30 s of hearing it over and over,
            // it's the one.
            let repeated = (mashupMode || now - listeningSince > 30) && hits >= 3 && hits >= rivalHits * 2
            // Recognition wants to replace the song on screen, but the singing still matches
            // its lyrics: recognition is mislabelling this recording (Koi Ladki Hai heard
            // as Chak Dum Dum). The words win.
            if !noRealSong, !mashupMode, chain >= needed, singingMatchesCurrentSong() {
                print("[Undersong] match \(identity.title): ignored, the singing still matches \(song?.title ?? "the current song")")
                return
            }
            guard chain >= needed || repeated, !currentStillHeard else {
                // Recognition isn't sure yet, but the singing can settle it sooner: start
                // checking this song's lyrics against the words right away.
                if noRealSong, needsVerification(group), !looksForeign(identity), pendingVerification == nil {
                    pendingVerification = (group, identity, songTime - now, speed, artwork, now, true)
                    print("[Undersong] verifying \(identity.title) early (\(chain)/\(needed) matches)")
                    Task { await self.verifyPending() }
                }
                print("[Undersong] match \(identity.title) at \(Int(songTime))s: \(chain)/\(needed) in step\(currentStillHeard ? ", current song still heard" : "")")
                return
            }
            // Covers and spellings of one song ("Ham Ko", "Humko Humise Chura Lo"): look up
            // the fullest title heard.
            let fullest = recentMatches.filter { $0.group == group }.map(\.identity).max { $0.title.count < $1.title.count }
            recentMatches.removeAll { $0.group != group }
            tentativeSong = nil
            if let fullest, fullest.title.count > identity.title.count + 3 {
                print("[Undersong] confirmed \(group) as \(fullest.title)\(repeated && chain < needed ? " (heard \(hits) times)" : "")")
                await identified(fullest, songTime: rawSongTime, speed: speed, artwork: artwork, at: clock, viaMic: false)
                return
            }
        }
        // Found before to have no lyrics and nothing naming it: it stays a guess until the
        // title on screen names it.
        if unbackedGroups.contains(group), !titleOnScreenNames(identity) {
            if song == nil { tentativeSong = looksForeign(identity) ? nil : identity }
            return
        }
        // Before showing a song recognition named, check its lyrics against the first sung
        // words (when singing is heard online): recognition sometimes names the wrong one.
        if needsVerification(group) {
            if pendingVerification?.group != group {
                pendingVerification = (group, identity, songTime - now, speed, artwork, now, false)
                tentativeSong = looksForeign(identity) ? nil : identity
                print("[Undersong] verifying \(identity.title) against the singing")
                Task { await self.verifyPending() }
            } else if viaMic {
                // Another match in step: it may settle the check now, not at the next 2 s look.
                Task { await self.verifyPending() }
            }
            return
        }
        // A mashup coming back to a song it already played: switch straight back.
        if let known = songLyrics[key] {
            medley.activate(songKey: key, lyrics: known, songTime: songTime, atClock: now)
            songStartedAt = now
            showSong(key, note: true)
            return
        }

        // A new song soon after the last one started is the next part of a mashup or
        // medley: keep the earlier songs, and on the free tier it doesn't cost another song.
        let partOfMashup = song != nil && usage.policy.isMedleySwitch(previousSongStartedAt: songStartedAt, now: now)
        if !partOfMashup {
            medley = MedleyTracker()
            songLyrics = [:]
            songIdentities = [:]
        }
        songStartedAt = now
        lastCurrentMatchAt = now
        song = identity
        songIdentities[key] = identity
        artworkURL = artwork
        if abs(speed - 1) > 0.05 { syncNote = speed > 1 ? "Sped-up version detected" : "Slowed version detected" }
        heardSpeed = abs(speed - 1) > 0.03 ? (speed, key) : nil

        let load: () async -> Void = { [weak self] in
            guard let self else { return }
            if !partOfMashup { self.phase = .loadingLyrics }
            let saved = self.savedSong(for: identity)
            // A copy saved in English letters ("Teri meri prem kahani…") can't be shown in Urdu
            // or Hindi script: for a Hindi/Urdu listener, look for one in the song's own script first.
            if let saved, let lyrics = saved.lyrics, lyrics.script == .latin, self.settings.useCommunityLyrics,
               self.settings.listeningLanguages.contains(where: \.isHindustani),
               let fresh = await self.fetchCommunityLyrics(identity), fresh.script != .latin {
                print("[Undersong] saved copy of \(identity.title) is in English letters: using one in \(fresh.script) instead")
                await self.present(fresh, for: identity, songTime: songTime + (SessionClock.now - now), sourceName: self.lastFoundSourceName)
            } else if let saved, let lyrics = self.savedLyrics(saved), lyrics.source != .audio {
                await self.present(lyrics, for: identity, alreadyTranslated: Self.isTranslated(lyrics, saved: saved, target: self.settings.targetLanguage),
                                   songTime: songTime + (SessionClock.now - now))
            } else if self.settings.useCommunityLyrics, let lyrics = await self.fetchCommunityLyrics(identity) {
                // Found since only what was heard could be kept: a real copy replaces it.
                await self.present(lyrics, for: identity, songTime: songTime + (SessionClock.now - now), sourceName: self.lastFoundSourceName)
            } else if let saved, let lyrics = self.savedLyrics(saved), lyrics.lines.filter({ !$0.text.isEmpty }).count >= 8 {
                // No lyrics anywhere, but the words heard last time were kept: start with those.
                print("[Undersong] no copy online for \(identity.title): using the \(lyrics.lines.count) lines heard last time")
                await self.present(lyrics, for: identity, alreadyTranslated: Self.isTranslated(lyrics, saved: saved, target: self.settings.targetLanguage),
                                   songTime: songTime + (SessionClock.now - now))
            } else {
                self.beginTranscribing()
            }
        }
        if partOfMashup { await load() } else { await gate(identity, then: load) }
        if partOfMashup, let part = mashupPart { syncNote = "Mashup: song \(part.index) of \(part.count), \(identity.title)" }
    }

    /// Makes a song already loaded in this session the one on screen.
    private func showSong(_ key: String, note: Bool) {
        guard let lyrics = songLyrics[key] else { return }
        song = songIdentities[key]
        self.lyrics = lyrics
        phase = .following
        lastLineIndex = nil
        if let language = lyrics.language, language != transcriber.language, micPause == nil {
            transcriber.start(language: language)
        }
        songLanguage = lyrics.language ?? songLanguage
        if note, let part = mashupPart, let title = song?.title {
            syncNote = "Mashup: song \(part.index) of \(part.count), \(title)"
        }
        // Finish any lines this song didn't get translated before the mashup moved on.
        Task { await translateAll() }
    }

    // MARK: - Titles (Share to Undersong, Safari, screen reading)

    private var lastTitleHintAt: Double = SharedStore.defaults.double(forKey: SharedStore.Key.titleHintAt)
    private var lastTitleHintCheck: TimeInterval = 0
    private var lastScreenCheck: TimeInterval = 0
    /// When the title on screen was first read, to log how soon its lyrics showed.
    private var titleSeen: (title: String, at: TimeInterval)?
    /// When a skip in the video was last followed (see `followPlayerTime`).
    private var lastPlayerJumpAt: TimeInterval = 0
    private(set) var isResolvingTitle = false

    /// Picks up a title another part of Undersong handed over through the App Group.
    func checkTitleHint() {
        let d = SharedStore.defaults
        let at = d.double(forKey: SharedStore.Key.titleHintAt)
        guard at > lastTitleHintAt, let title = d.string(forKey: SharedStore.Key.titleHint) else { return }
        lastTitleHintAt = at
        // Ignore stale hints (shared a long time ago, before the app ran).
        guard Date().timeIntervalSince1970 - at < 600 else { return }
        let url = d.string(forKey: SharedStore.Key.titleHintURL).flatMap(URL.init(string:))
        Task { await useTitle(title, url: url) }
    }

    /// Pasted text that's a list of songs with times, not timed lyrics (an .lrc's
    /// "[00:12.34] line" has times too): most lines carry a time, and none in brackets.
    static func looksLikeSongList(_ text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count >= 2, lines.count <= 80,
              text.range(of: #"(?m)^\[\d{1,2}:\d{2}[.:]\d{2,3}\]"#, options: .regularExpression) == nil else { return false }
        let timed = lines.filter { $0.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) != nil }
        return Double(timed.count) / Double(lines.count) >= 0.6
    }

    private static let pastedListsKey = "pastedMashupLists.v1"

    /// A song list the listener pasted for the mashup on screen: the video's time then
    /// names each song as it comes. Kept for that video, so it works next time too.
    func useMashupList(_ timeline: MashupTimeline, text: String) async {
        if !isActive { await start() }
        guard isActive else { return }
        let title = lastScreenTitle ?? mashupName ?? "Mashup"
        let key = Self.timelineKey(title)
        mashupMode = true
        recognizer.shortWindows = true
        if mashupName == nil { mashupName = title }
        timelines[key] = timeline
        pastedTimeline = timeline
        var lists = SharedStore.defaults.dictionary(forKey: Self.pastedListsKey) as? [String: String] ?? [:]
        lists[key] = String(text.prefix(8000))
        if lists.count > 50, let other = lists.keys.first(where: { $0 != key }) { lists[other] = nil }
        SharedStore.defaults.set(lists, forKey: Self.pastedListsKey)
        print("[Undersong] mashup songs (pasted): \(timeline.entries.map { "\(Int($0.start))s \($0.title)" }.joined(separator: ", "))")
        syncNote = "Mashup: your list of \(Set(timeline.entries.map(\.title)).count) songs"
        if mashupOffsets[key] != nil {
            activate(timelineKey: key)
        } else {
            await prefetch(timeline, around: 0)
        }
    }

    /// A list pasted for this video before.
    private func pastedList(for key: String) -> MashupTimeline? {
        (SharedStore.defaults.dictionary(forKey: Self.pastedListsKey) as? [String: String])?[key].flatMap(MashupTimeline.parse)
    }

    /// The list pasted this session, for a mashup recognition names under another title.
    private var pastedTimeline: MashupTimeline?

    /// A list of song names the user typed for a mashup.
    func useSongList(_ text: String) async {
        let names = text.components(separatedBy: CharacterSet(charactersIn: ",\n;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        guard !names.isEmpty else { return }
        print("[Undersong] mashup list: \(names)")
        mashupMode = names.count > 1
        await useTitle(names.count > 1 ? "Mashup | " + names.joined(separator: " x ") : names[0])
    }

    /// Finds lyrics from a video or song title. Mashup titles preload every song they
    /// name, so the lyrics switch as soon as the singing moves to the next one.
    func useTitle(_ raw: String, url: URL? = nil) async {
        // Captions name nothing: the title only labels the card.
        if isCaptions {
            if phase == .transcribing, let song, song.artist == "Live captions" {
                self.song = SongIdentity(title: MediaTitleParser.parse(raw).candidates.first?.title ?? raw, artist: song.artist)
                captionsSong = self.song
            }
            return
        }
        let parsed = MediaTitleParser.parse(raw)
        print("[Undersong] title hint \"\(raw)\" → \(parsed.isMashup ? "mashup \(parsed.mashupSongs)" : "\(parsed.candidates.map(\.title))")")
        // A mashup's title often names only its singers ("90s Romantic Mashup | Udit Narayan X
        // Alka Yagnik"): no songs to look up, but its song list can still be found.
        let isMashupTitle = parsed.isMashup || MediaTitleParser.mashupWords.contains(where: raw.lowercased().contains)
        guard !parsed.candidates.isEmpty || isMashupTitle, settings.hasOnboarded else { return }
        if !isActive { await start() }
        guard isActive else { return }
        isResolvingTitle = true
        defer { isResolvingTitle = false }

        if isMashupTitle {
            // A mashup came on after a song: the last song's lyrics don't belong to it.
            if song != nil, !mashupMode, mashupName != raw, !titleNamesCurrentSong(raw) {
                let shown = lastScreenTitle ?? raw
                moveToNextVideo(shown)
                triedScreenTitles.insert(shown)
            }
            mashupMode = true
            recognizer.shortWindows = true
            if mashupName == nil { mashupName = raw }
            // The app's own player knows the video: its song list, not one found by its title
            // (the 90s Roadtrip Mashup's title search found another video, with no times).
            let playing = url ?? embeddedVideo.flatMap { $0.title == raw ? URL(string: "https://www.youtube.com/watch?v=\($0.id)") : nil }
            lookUpTimeline(title: raw, artist: "", url: playing)
            var first = true
            // Four songs at a time, so a mashup's songs are all ready quickly.
            let finder = lyricsFinder
            var ready: [(SongIdentity, LyricsFinder.Found)] = []
            let named = Array(parsed.candidates.prefix(12))
            for start in stride(from: 0, to: named.count, by: 4) {
                let batch = Array(named[start..<min(named.count, start + 4)])
                let found = await withTaskGroup(of: (Int, LyricsFinder.Found?).self) { group in
                    for (i, candidate) in batch.enumerated() { group.addTask { (i, await finder.find(candidate)) } }
                    var out: [Int: LyricsFinder.Found] = [:]
                    for await (i, f) in group { if let f { out[i] = f } }
                    return out
                }
                ready = batch.indices.compactMap { i in found[i].map { (batch[i], $0) } }
                for (candidate, found) in ready {
                    let key = candidate.stableKey
                    if first, song == nil || phase != .following {
                        first = false
                        medley = MedleyTracker()
                        songLyrics = [:]
                        songIdentities = [:]
                        song = candidate
                        songStartedAt = SessionClock.now
                        await gate(candidate) { [weak self] in await self?.present(found.lyrics, for: candidate, sourceName: found.sourceName) }
                    } else {
                        first = false
                        songLyrics[key] = found.lyrics
                        songIdentities[key] = candidate
                        medley.add(songKey: key, lyrics: found.lyrics)
                        songSources[key] = (found.lyrics.isSynced ? .synced : .plain, found.sourceName)
                    }
                }
            }
            syncNote = songLyrics.isEmpty ? "Mashup: looking for its list of songs…" : "Mashup: \(songLyrics.count) songs ready from the title"
            return
        }

        // The song's own lyrics are looked up straight away, alongside the version's below,
        // so whichever is needed is ready as soon as it can be.
        // The video's length, when the player showed it: the copy timed for this cut of the
        // song (film or album) is the one LRCLIB ranks first. Not for remixes, which differ.
        var guesses = parsed.candidates
        if let length = playerDuration.flatMap({ $0.title == raw ? $0.length : nil }),
           MediaTitleParser.versionLabel(raw).map(MediaTitleParser.isRearranged) != true, !MediaTitleParser.changesSpeed(raw) {
            guesses = guesses.map { var g = $0; if g.duration == nil { g.duration = length }; return g }
        }
        let finder = lyricsFinder
        let general = Task { [guesses] in await finder.find(candidates: guesses) }
        // A remix or other rearranged version: its own lyrics first, when LRCLIB has them.
        // Screen titles are often cut short ("(Farooq Got Audic…"): the video's full title
        // names the version.
        var full = raw
        if MediaTitleParser.versionLabel(raw) == nil, raw.contains("("), !raw.contains(")") || raw.hasSuffix("…") || raw.hasSuffix("...") {
            if let video = await lookUpVideo(raw), Self.isSameVideo(video.title, shownAs: raw) {
                if lastScreenTitle == raw { videoTitle = (video.title, raw) }
                full = video.title
            }
        }
        if let label = MediaTitleParser.versionLabel(full), MediaTitleParser.isRearranged(label),
           let base = MediaTitleParser.parse(full).candidates.first?.title,
           let (identity, found) = await lyricsFinder.findVersion(of: base, label: label,
                                                                  length: playerDuration.flatMap { $0.title == raw ? $0.length : nil }) {
            general.cancel()
            print("[Undersong] title → this version's own lyrics: \(identity.title) / \(identity.artist)")
            titleSong = (identity, SessionClock.now)
            versionLyricsFor = raw
            medley = MedleyTracker()
            songLyrics = [:]
            songIdentities = [:]
            song = identity
            songIdentities[identity.stableKey] = identity
            songStartedAt = SessionClock.now
            await gate(identity) { [weak self] in await self?.present(found.lyrics, for: identity, sourceName: found.sourceName) }
            return
        }
        var hit = await general.value
        if hit.map({ $0.1.lyrics.lines.filter { !$0.text.isEmpty }.count < 4 }) ?? true {
            // A remix or cover title often doesn't name the song well ("Baazigar (Farooq Got
            // Audio Remix)"). The video's own page usually does: its full title, and the
            // description's credits ("Original Song: …, Singers: …").
            // YouTube's search returns its best guess, often another video ("SZA - Saturn
            // (Acapella)" for "VOCALS ONLY ACAPELLA"): only the video on screen counts.
            if let video = await lookUpVideo(raw), Self.isSameVideo(video.title, shownAs: raw) {
                if lastScreenTitle == raw { videoTitle = (video.title, raw) }
                var fromVideo = MediaTitleParser.songsInDescription(video.description) + MediaTitleParser.parse(video.title).candidates
                // The same length rule as the title's guesses: a cover or a film cut of
                // another length loses to the copy timed like this video.
                if let length = video.duration ?? guesses.first?.duration, length > 20,
                   MediaTitleParser.versionLabel(video.title).map(MediaTitleParser.isRearranged) != true,
                   !MediaTitleParser.changesSpeed(video.title), !MediaTitleParser.changesSpeed(raw) {
                    fromVideo = fromVideo.map { var g = $0; if g.duration == nil { g.duration = length }; return g }
                }
                let fresh = fromVideo.filter { !guesses.contains($0) && !parsed.candidates.contains($0) }
                print("[Undersong] title \"\(raw)\": the video is \"\(video.title)\", trying \(fresh.prefix(6).map(\.title))")
                if !fresh.isEmpty { hit = await lyricsFinder.find(candidates: Array(fresh.prefix(8))) }
            }
        }
        // No lyrics site has it: lyrical uploads often have the whole song in the description.
        // A talk (a bayan, a lecture) has no lyrics: its description is credits and search tags.
        if hit.map({ $0.1.lyrics.lines.filter { !$0.text.isEmpty }.count < 4 }) ?? true,
           !MediaTitleParser.isTalk(raw), !MediaTitleParser.isTalk(videoTitle?.title ?? ""),
           let fromDescription = await descriptionLyrics(for: raw) {
            let identity = parsed.candidates.first ?? SongIdentity(title: raw, artist: "")
            var lyrics = fromDescription
            lyrics.language = songLanguage
            hit = (identity, LyricsFinder.Found(lyrics: lyrics, sourceName: "the video's description"))
            print("[Undersong] lyrics from the video's description: \(lyrics.lines.filter { !$0.text.isEmpty }.count) lines for \(identity.title)")
        }
        // Or the copy kept on this phone: the words heard the last time it played.
        if hit.map({ $0.1.lyrics.lines.filter { !$0.text.isEmpty }.count < 4 }) ?? true,
           let kept = parsed.candidates.compactMap({ c in self.savedSong(titled: c.title).flatMap { s in s.lyrics.map { (s.identity, $0) } } })
               .first(where: { $0.1.lines.filter { !$0.text.isEmpty }.count >= 8 }) {
            hit = (kept.0, LyricsFinder.Found(lyrics: kept.1, sourceName: kept.1.source == .audio ? "what was heard last time" : "your library"))
            print("[Undersong] title \"\(raw)\": no copy online, using the saved one for \(kept.0.title)")
        }
        guard let (guessed, found) = hit,
              found.lyrics.lines.filter({ !$0.text.isEmpty }).count >= 4 else {
            print("[Undersong] no usable lyrics for the title \"\(raw)\"")
            return
        }
        // "米津玄師 Kenshi Yonezu - Lemon": the guess may have the artist as the song. When the
        // copy's own song title is in the video's title, show its names instead.
        var identity = guessed
        if let named = found.lyrics.recordTitle, let artist = found.lyrics.recordArtist,
           TextNormalizer.normalize(named).count >= 2, TextNormalizer.normalize(raw).contains(TextNormalizer.normalize(named)),
           TextNormalizer.normalize(identity.title) != TextNormalizer.normalize(named),
           !TextNormalizer.normalize(identity.title).contains(TextNormalizer.normalize(named)) {
            print("[Undersong] title: the copy is \(named) / \(artist), named in the title: showing that, not \(identity.title)")
            identity = SongIdentity(title: named, artist: artist)
            identity.duration = guessed.duration ?? found.lyrics.duration
        }
        guard song?.stableKey != identity.stableKey || phase != .following else { return }
        // Song recognition already named a version of this song ("Are Re Are, Pt. 2" for
        // "Are Re Are"): it knows the exact recording and where we are, so keep it.
        if let heard = pendingVerification?.identity ?? song, !conflictsWithTitle(heard, title: identity),
           recentMatches.contains(where: { $0.group == Self.songGroup(heard) && SessionClock.now - $0.clock < 120 }) {
            print("[Undersong] title \(identity.title) agrees with recognition's \(heard.title): keeping that version and its timing")
            titleSong = (heard, SessionClock.now)
            return
        }
        // Recognition already named another song (before the title could be read). On
        // vocals-only and slowed uploads it names look-alikes ("Dhadkan" for "Aaja We
        // Mahiya"): the title wins unless the singing clearly fits recognition's song better.
        if let current = song, phase == .following, let shown = lyrics, conflictsWithTitle(current, title: identity) {
            let heard = cloudWords.filter { $0.time >= SessionClock.now - 40 }
            let language = settings.listeningLanguages.first
            let roman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
            func fit(_ l: Lyrics) -> (words: Int, share: Double) {
                let a = LyricAligner(lyrics: l)
                let m = [a.align(roman), a.align(heard)].compactMap { $0 }.max { $0.confidence < $1.confidence }
                return (m?.matchedWords ?? 0, m?.confidence ?? 0)
            }
            let recognised = fit(shown), titled = fit(found.lyrics)
            if recognised.words >= 6, recognised.share >= titled.share + 0.15 {
                print("[Undersong] title names \(identity.title), but the singing fits \(current.title) better (\(Int(recognised.share * 100))% vs \(Int(titled.share * 100))%): keeping it")
                return
            }
            print("[Undersong] title names \(identity.title), not \(current.title) (singing \(Int(titled.share * 100))% vs \(Int(recognised.share * 100))%): the title wins")
            rejectedGroups[Self.songGroup(current)] = SessionClock.now
            verifiedGroups.remove(Self.songGroup(current))
            recentMatches.removeAll { $0.group == Self.songGroup(current) }
        }
        print("[Undersong] title → \(identity.title) / \(identity.artist) from \(found.sourceName)")
        titleSong = (identity, SessionClock.now)
        // A remix whose own copy was found ("Haare Haare" by Nuh Beats for "Nuh Beats -
        // Haare Haare (Remix)"): its artist is named in the title and it's as long as the video.
        versionLyricsFor = nil
        if MediaTitleParser.versionLabel(full).map(MediaTitleParser.isRearranged) == true,
           let artist = found.lyrics.recordArtist.map(TextNormalizer.normalize), artist.count >= 3,
           TextNormalizer.normalize(full).contains(artist),
           let length = found.lyrics.duration ?? identity.duration {
            var video = playerDuration.flatMap { $0.title == raw ? $0.length : nil }
            if video == nil, let v = await lookUpVideo(raw), Self.isSameVideo(v.title, shownAs: raw) { video = v.duration }
            if let video, abs(length - video) <= 4 {
                versionLyricsFor = raw
                print("[Undersong] title → these are this version's own lyrics (\(found.lyrics.recordArtist ?? "") is named in the title, \(Int(length)) s like the video)")
            }
        }
        medley = MedleyTracker()
        songLyrics = [:]
        songIdentities = [:]
        song = identity
        songIdentities[identity.stableKey] = identity
        songStartedAt = SessionClock.now
        syncNote = "Found from the title. Lining up with the singing…"
        await gate(identity) { [weak self] in await self?.present(found.lyrics, for: identity, sourceName: found.sourceName) }
    }

    // MARK: - Screen reading (YouTube app and others)

    private var screenReader = ScreenTextInterpreter()
    private var lastScreenAt: Double = 0
    private var screenWords: [HeardWord] = []
    private var triedScreenTitles: Set<String> = []
    /// Undersong's own words, which show up when its window is in the screen recording.
    static let ownPhrases = ["Play a song nearby", "Listening…", "Finding the song…", "Checking the song…", "Tap ▶ to listen",
                             "Finding your place in the song…", "Translating what it hears…", "Finding the words…",
                             "Paused for your call", "Waiting for the microphone…", AppBrand.name,
                             "Lyrics matched", "Checking…", "Not confirmed", "(music playing)", "Song ended",
                             "Listening with the mic…", "Waiting for the singing…", "Listening for the song…",
                             "This video is playing in picture in picture."]

    #if DEBUG
    private var lastDebugCopy: TimeInterval = 0
    /// Development only: the extension's picture of the player area lives in the App Group,
    /// which the Mac can't read; keep a copy in the app's Documents.
    private func copyDebugFrame() {
        let now = SessionClock.now
        guard now - lastDebugCopy > 15,
              let source = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroup)?
                .appendingPathComponent("debug-frame.jpg"),
              let target = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                .appendingPathComponent("debug-frame.jpg"),
              let data = try? Data(contentsOf: source) else { return }
        lastDebugCopy = now
        try? data.write(to: target)
    }
    #endif

    /// Video titles of songs are long or punctuated ("Are Re Are Song | Dil To Pagal Hai",
    /// "Tum Hi Ho (Lyrics)"); a two-word banner ("price drop") isn't one.
    /// Whether the screen's title names the song showing. The first title read while a
    /// recognised song shows (Undersong was in front until then) must still be checked.
    private func titleNamesCurrentSong(_ title: String) -> Bool {
        guard let song else { return false }
        let name = TextNormalizer.normalize(LRCLIBClient.cleanTitle(song.title))
        return name.count >= 3 && TextNormalizer.normalize(title).contains(name)
    }

    static func looksLikeSongTitle(_ title: String) -> Bool {
        // Big words on the video itself ("VOCALS ONLY ACAPELLA") describe the version, not the song.
        guard MediaTitleParser.namesASong(title) else { return false }
        let t = title.lowercased()
        // The second line of a wrapped title ("Hai | Shah Rukh Khan, Madhur…"): one word
        // before the first separator isn't a song's name.
        if let first = t.components(separatedBy: "|").first, t.contains("|"),
           first.split(separator: " ").count < 2 { return false }
        if t.split(separator: " ").count >= 3 { return true }
        return ["|", " - ", " – ", "(", "[", "song", "lyric", "video", "audio", "official", "full"].contains { t.contains($0) }
    }

    /// When screen reading last saw an ad's labels. While one shows, its sound and text
    /// are ignored, and the song carries on when it ends.
    private var adSeenAt: TimeInterval = -1000
    private(set) var adShowing = false

    private var lastAdReadingAt: TimeInterval = -.infinity
    private var adStartedAt: TimeInterval = 0

    private func updateAdState() {
        let showing = isScreenReading && SessionClock.now - adSeenAt < 4
        guard showing != adShowing else { return }
        adShowing = showing
        // The ad's labels are seen a moment after it starts: the song stopped about then.
        if showing { adStartedAt = min(SessionClock.now, adSeenAt + 0.5) - 1 }
        appAudio.isPaused = showing
        if !showing { print("[Undersong] ad over: listening again") }
    }
    private var lastScreenTitle: String?
    private var screenLanguages: [String] = []
    #if DEBUG
    private var lastTitleSeenAt: TimeInterval = 0
    private var lastTitleDump: TimeInterval = 0
    #endif
    /// The playing video's full title from YouTube, for the screen title it belongs to
    /// (screen titles are often cut short: "Baadshah O Baadshah (Farooq Got Audic…").
    private var videoTitle: (title: String, screenTitle: String)?
    /// The version playing, when it isn't the original: "Farooq Got Audio Remix".
    var versionLabel: String? {
        guard isTitleSongShown || titleSong != nil, let screen = lastScreenTitle else { return nil }
        let full = videoTitle.flatMap { $0.screenTitle == screen ? $0.title : nil } ?? screen
        guard let label = MediaTitleParser.versionLabel(full), let song,
              !TextNormalizer.normalize(song.title).contains(TextNormalizer.normalize(label)) else { return nil }
        return label
    }
    /// The song's name as shown, with the version: "Baadshah O Baadshah (Farooq Got Audio Remix)".
    var shownTitle: String? {
        guard let song else { return nil }
        guard let label = versionLabel else { return song.title }
        return "\(song.title) (\(label))"
    }
    /// A remix rearranges the song: the video's clock doesn't match the lyrics' timing, so
    /// only the sung words (and a double-tap on the line) can place them.
    var isRemixVideo: Bool {
        // The version's own lyrics (the remix's, from the title) follow the video's clock.
        if let own = versionLyricsFor, own == lastScreenTitle { return false }
        if versionLabel.map(MediaTitleParser.isRearranged) == true { return true }
        // A producer's credit cut short on screen ("(Farooq Got Audic") that names the
        // channel it's on (@farooqgotaudio): that channel's version, a remix.
        guard isTitleSongShown, let channel = screenChannel?.name, let screen = lastScreenTitle,
              let open = screen.lastIndex(where: { $0 == "(" || $0 == "[" }) else { return false }
        func squash(_ s: Substring) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let credit = squash(screen[open...]), name = squash(Substring(channel))
        guard credit.count >= 6, name.count >= 6 else { return false }
        return credit.contains(name) || name.hasPrefix(String(credit.prefix(min(credit.count, 10))))
    }
    /// The screen title whose version (a remix) has its own lyrics showing.
    private var versionLyricsFor: String?

    /// A vocals-only version ("Vocals Only", "Without Music", "Acapella"): song recognition
    /// rarely knows these, so the sung words do the naming and placing.
    var isVocalsOnly: Bool {
        guard let title = lastScreenTitle ?? song?.title else { return false }
        return title.range(of: #"\b(vocals? only|only vocals|voice only|without music|no music|music removed|acapp?ella|a cappella|isolated vocals|without instruments)\b"#,
                           options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// True while the user has screen reading (Screen Recording › Undersong) running.
    private(set) var isScreenReading = false
    /// Screen reading was started but iOS has ended it (a new build was installed, or
    /// memory ran short): the title can't be read until it's started again.
    private(set) var screenReadingStopped = false
    /// The mic hasn't settled on a song for a while, or keeps hearing different ones:
    /// time to offer screen reading or Share.
    var needsHelpIdentifying: Bool {
        guard isActive, !isResolvingTitle else { return false }
        if phase == .listening, SessionClock.now - listeningSince > 15 { return true }
        if song == nil, Set(recentMatches.map(\.group)).count >= 3 { return true }
        return phase == .transcribing && song == nil
    }

    /// Reads what the broadcast extension last saw: the title finds the song, captions
    /// and transcript lines line the lyrics up like words the mic heard, and English
    /// captions (YouTube's auto-translate) become the translation of the current line.
    /// The playing video's title, read off the screen or given by the app's own player.
    private func noteScreenTitle(_ title: String) {
        // A new title on screen means a new video: expect a new song right away.
        let previous = lastScreenTitle
        let changed = previous != nil && previous != title
        lastScreenTitle = title
        if titleSeen?.title != title { titleSeen = (title, SessionClock.now) }
        if changed { songBoundaryAt = SessionClock.now; stickers = []; captionSpans = [:]; timingKey = nil; print("[Undersong] new video on screen") }
        // Autoplay or a playlist moved on: drop the last song's lyrics and start on this one.
        if changed, let previous, isNextVideo(title, after: previous) { moveToNextVideo(title) }
        if !Self.looksLikeSongTitle(title) {
            if triedScreenTitles.insert(title).inserted { print("[Undersong] screen title \"\(title)\" doesn't look like a song: ignored") }
        } else if (phase != .following || changed || !titleNamesCurrentSong(title)), !isResolvingTitle, triedScreenTitles.insert(title).inserted {
            Task {
                if await recallVideo(title) { return }
                await useTitle(title)
            }
        }
        if Self.looksLikeSongTitle(title), captionedVideo?.title != title, captionChecks.insert(title).inserted {
            checkForCaptions(title)
        }
        if changed { listenAligner = nil; listenMapTitle = nil }
        // Maps are made for versions that don't follow the song (remixes, edits, vocals-only):
        // only those are looked up, to spend no lookups on ordinary uploads.
        if Self.looksLikeSongTitle(title), MediaTitleParser.versionLabel(title) != nil
            || title.range(of: #"\b(remix|mix|mashup|vocals?|edit|version|slowed|reverb|sped|lofi|lo-fi)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            lookUpListenMap(title)
        }
    }

    private func readScreen() {
        #if DEBUG
        copyDebugFrame()
        #endif
        let d = SharedStore.defaults
        // iOS ends the broadcast without a word to it when a new build is installed (and
        // sometimes under memory pressure), leaving its "on" flag set: trust the flag only
        // while the extension is still heard from.
        let flagged = d.bool(forKey: SharedStore.Key.screenReading)
        let on = SharedStore.screenReadingAlive
        if on != isScreenReading || (flagged && !on) != screenReadingStopped {
            if on { print("[Undersong] screen reading on") }
            else if flagged {
                let beat = d.double(forKey: SharedStore.Key.screenReadingBeat)
                print("[Undersong] screen reading stopped: nothing from the broadcast for \(beat > 0 ? "\(Int(Date().timeIntervalSince1970 - beat)) s" : "ever")")
            } else { print("[Undersong] screen reading off") }
        }
        isScreenReading = on
        screenReadingStopped = flagged && !on
        // The app's own player says what's playing: the screen adds nothing.
        guard embeddedVideo == nil else { return }
        guard isScreenReading, let data = d.data(forKey: SharedStore.Key.screenText),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let at = body["at"] as? Double, at > lastScreenAt else { return }
        lastScreenAt = at
        if let langs = body["langs"] as? [String], langs != screenLanguages {
            screenLanguages = langs
            print("[Undersong] screen text reader languages: \(langs)")
        }
        let age = Date().timeIntervalSince1970 - at
        guard age < 5 else { return }
        let items = (body["items"] as? [[String: Any]] ?? []).compactMap { item -> ScreenTextInterpreter.Item? in
            // The status bar (the phone's clock, "10:33") isn't the video's.
            guard let t = item["t"] as? String, (item["y"] as? Double ?? 0) > 0.035 else { return nil }
            return .init(text: t, x: item["x"] as? Double ?? 0, y: item["y"] as? Double ?? 0,
                         w: item["w"] as? Double ?? 0, h: item["h"] as? Double ?? 0)
        }
        // Our own floating window shows up in the recording: don't read it back.
        // Undersong itself on screen (its own app, not a video): nothing to read.
        guard UIApplication.shared.applicationState != .active || SimulatedPlay.isOn else { return }
        let own = [currentLine, nextLine].compactMap { $0 }.flatMap { [$0.text, $0.translation, $0.transliteration].compactMap { $0 } }
            + [song?.title, song?.artist, syncNote, waitingTitle, shownTime, statusLine, lyricsCredit, videoCredit].compactMap { $0 } + Self.ownPhrases
        let reading = screenReader.read(items, ignoring: own, landscape: body["landscape"] as? Bool ?? false)
        if reading.isAd {
            // Twice in a row (a label flashing past isn't an ad), and not while song
            // recognition keeps hearing the song itself.
            let now = SessionClock.now
            defer { lastAdReadingAt = now }
            guard now - lastAdReadingAt < 3.5 else { return }
            if song != nil, now - lastCurrentMatchAt < 15 {
                if !adShowing { print("[Undersong] ad label on screen, but the song is still heard: ignoring it") }
                return
            }
            if !adShowing { print("[Undersong] ad on screen: not listening until it ends") }
            adSeenAt = now
            updateAdState()
            return
        }

        if let title = reading.title { print("[Undersong] screen title: \(title)") }
        #if DEBUG
        // No title for a while: show what was on screen where titles sit, to see why.
        if reading.title != nil { lastTitleSeenAt = SessionClock.now }
        else if SessionClock.now - lastTitleSeenAt > 12, SessionClock.now - lastTitleDump > 20 {
            lastTitleDump = SessionClock.now
            let rows = items.filter { $0.y > 0.2 && $0.y < 0.65 }.sorted { $0.y < $1.y }.prefix(12)
                .map { String(format: "%.3f/%.3f/%.2f ", $0.y, $0.h, $0.x) + "\"\($0.text.prefix(60))\"" }
            print("[Undersong] no screen title for \(Int(SessionClock.now - lastTitleSeenAt)) s (landscape \(body["landscape"] as? Bool ?? false)); rows y/h/x: \(rows.joined(separator: " · "))")
        }
        #endif
        if let channel = reading.channel, channel != screenChannel?.name || reading.title != nil && reading.title != screenChannel?.title {
            if channel != screenChannel?.name { print("[Undersong] channel on screen: \(channel)") }
            screenChannel = (channel, reading.title ?? lastScreenTitle)
        }
        if let title = reading.title { noteScreenTitle(title) }
        let clock = SessionClock.now - age
        // The player's clock ("1:23 / 4:56") places a title-found song that recognition
        // hasn't, and keeps it in time while recognition can't (see `followPlayerTime`).
        if let total = reading.playerDuration, total > 20 { playerDuration = (total, lastScreenTitle) }
        let followsMashupVideo = mashupMode && lastScreenTitle.map { timelines[Self.timelineKey($0)] != nil } == true
        if phase == .following && isTitleSongShown || followsMashupVideo, let title = lastScreenTitle, playerDuration?.title != title {
            lookUpVideoLength(title)
        }
        if let t = reading.playerTime {
            // A displayed "0:42" means the video is between 42.0 and 43.0 s at that frame.
            if isRecordingTiming { timing.noteVideoClock(t + 0.5, at: clock - 0.15) }
            if listenAligner != nil, listenMapTitle == lastScreenTitle {
                let before = listenAligner?.offset
                listenAligner?.add(videoTime: t + 0.5, atClock: clock - 0.15)
                logListenAligner(before: before, at: clock)
            }
            // A displayed "0:42" means the video is between 42.0 and 43.0 s at that frame.
            if followsMashupVideo { followMashupVideo(t...(t + 1), seenAt: clock, exact: true) }
        }
        if let song, phase == .following, isTitleSongShown, let t = reading.playerTime {
            lastPlayerTimeReading = (t + 0.5, clock)
            followPlayerTime(t...(t + 1), seenAt: clock, song: song, from: "the player's time")
            // The bar and the time together give the video's real length: correct one
            // looked up for another upload of it.
            if let bar = body["bar"] as? Double, bar > 0.05, t > 15, let total = playerDuration, total.title == lastScreenTitle {
                let implied = (t + 0.5) / bar
                // The bar is read to about 1.5% of its width: early in the video that's a
                // big share of where it is, so only a clear difference counts.
                if abs(implied - total.length) / total.length > max(0.04, 0.015 / bar) {
                    print("[Undersong] video length: \(Int(total.length)) s doesn't fit the bar (\(String(format: "%.3f", bar)) at \(Int(t)) s → \(Int(implied)) s): using \(Int(implied)) s")
                    playerDuration = (implied, total.title)
                    lastBar = nil
                }
            }
        } else if reading.playerTime == nil, SessionClock.now - lastQuickBarAt > 3,
                  let bar = body["bar"] as? Double, let step = body["barStep"] as? Double, let barY = body["barY"] as? Double {
            // The quick bar-only readings (several a second) do this when they're coming in.
            useBar(bar, step: step, y: barY, seenAt: clock)
        }
        // Anything new can help line lyrics up (unrelated text just doesn't match), but
        // only real captions, in the caption spot of the video, are ever shown.
        for line in reading.newLines where !reading.captions.contains(line) {
            screenWords += TextNormalizer.tokens(line).map { HeardWord(text: $0, time: clock) }
        }
        if !reading.captions.isEmpty {
            print("[Undersong] screen captions: \(reading.captions)")
            if captionsTip { print("[Undersong] captions tip: captions are on now") }
            captionsSeen = (title: lastScreenTitle, at: SessionClock.now)
        }
        // Only captions the text reader really read: Hindi captions it can't read come
        // out as nonsense, which mustn't replace good lyrics or be translated.
        let captionLanguage = songLanguage ?? lyrics?.language ?? settings.listeningLanguages.first
        let readable = reading.captions.filter { ScreenTextInterpreter.isReadableCaption($0, language: captionLanguage) }
        if readable.count < reading.captions.count {
            print("[Undersong] screen captions: \(reading.captions.count - readable.count) unreadable line(s) dropped")
        }
        updateCaptionCrops(language: captionLanguage)
        // The quick strip readings write captions out as they appear (`readCaptionStrip`):
        // this reading, up to a second older, would only cut a growing caption short.
        let stripFlowing = phase == .transcribing && SessionClock.now - lastStripCaptionAt < 2
        if let at = body["crop"] as? Double, at > lastCropAt {
            lastCropAt = at
            // The iPhone couldn't read these captions: have the strip read online.
            if readable.count < reading.captions.count || reading.captions.isEmpty { readCaptionsOnline(language: captionLanguage, seenAt: clock) }
        }
        useCaptions(stripFlowing ? [] : readable, clock: clock)
        screenWords.removeAll { $0.time < SessionClock.now - 12 }
    }

    // MARK: The caption strip, read several times a second

    private var lastStripAt: Double = 0
    private var lastStripCaptionAt: TimeInterval = -.infinity
    private var stripLines: [String] = []
    private var stripCaptionTimes: [TimeInterval] = []
    private var wantsCaptionStrip = false

    /// Asks the screen recorder for quick readings of the caption strip while captions are
    /// being written out (no published lyrics: the video's captions are the words).
    private func updateCaptionStrip() {
        let want = isActive && isScreenReading && embeddedVideo == nil && phase == .transcribing && quranFollow == nil
        guard want != wantsCaptionStrip else { return }
        wantsCaptionStrip = want
        SharedStore.defaults.set(want, forKey: SharedStore.Key.wantsCaptionStrip)
    }

    /// The caption strip's quick readings: a caption line is held (and shown live) the
    /// moment it appears on the video, instead of at the next full reading.
    private func readCaptionStrip() {
        guard wantsCaptionStrip, UIApplication.shared.applicationState != .active || SimulatedPlay.isOn,
              let data = SharedStore.defaults.data(forKey: SharedStore.Key.screenCaptions),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let at = body["at"] as? Double, at > lastStripAt else { return }
        lastStripAt = at
        let age = Date().timeIntervalSince1970 - at
        guard age < 3 else { return }
        let landscape = body["landscape"] as? Bool ?? false
        let language = songLanguage ?? lyrics?.language ?? settings.listeningLanguages.first
        let lines = (body["items"] as? [[String: Any]] ?? []).compactMap { item -> ScreenTextInterpreter.Item? in
            guard let t = item["t"] as? String else { return nil }
            return .init(text: t, x: item["x"] as? Double ?? 0, y: item["y"] as? Double ?? 0, w: item["w"] as? Double ?? 0, h: item["h"] as? Double ?? 0)
        }
        .filter { ScreenTextInterpreter.isCaptionPlace($0, landscape: landscape) && ScreenTextInterpreter.isReadableCaption($0.text, language: language) }
        .sorted { $0.y < $1.y }
        .map(\.text)
        // A line still showing from the reading before (the older line of two) isn't new.
        let fresh = lines.filter { !stripLines.contains($0) }
        stripLines = lines
        guard !fresh.isEmpty else { return }
        if SessionClock.now - lastStripCaptionAt > 30 { print("[Undersong] screen captions: read from the caption strip as they appear") }
        lastStripCaptionAt = SessionClock.now
        stripCaptionTimes.append(lastStripCaptionAt)
        stripCaptionTimes.removeAll { $0 < lastStripCaptionAt - 20 }
        useCaptions(fresh, clock: SessionClock.now - age)
    }

    /// Caption lines that were really read (by the iPhone, or online), as the video plays.
    private func useCaptions(_ read: [String], clock: TimeInterval) {
        let readable = read.filter { !isOwnTextOrSticker($0) }
        for line in readable where !ScreenTextInterpreter.looksEnglish(line) {
            captionTimes.append(SessionClock.now)
        }
        captionTimes.removeAll { $0 < SessionClock.now - 25 }
        songCaptions += readable
        if songCaptions.count > 120 { songCaptions.removeFirst(songCaptions.count - 120) }
        // Captions that are lines of the lyrics shown confirm them, as sung words fitting
        // would: Shape of You, playing muted, switched to its own lyric captions at 3:30.
        if phase == .following, let lyrics, !readable.isEmpty,
           readable.contains(where: { HeardLineMatcher.match($0, in: [lyrics], language: lyrics.language) != nil }) {
            if SessionClock.now - captionsFitLyricsAt > 60 { print("[Undersong] the video's captions are lines of the lyrics shown: they fit") }
            captionsFitLyricsAt = SessionClock.now
            lyricsMatchedAt = SessionClock.now
        }
        // The video's own captions are the words exactly as sung, in time. When the lyrics
        // found don't fit this video (a remix, or never placed or confirmed), show the
        // captions instead, translated.
        if phase == .following, captionTimes.count >= 3, !readable.isEmpty,
           isRemixVideo || SessionClock.now - captionsFitLyricsAt > 30
            && (lyricsCheck == .unconfirmed || (songUnplaced && SessionClock.now - (shownSince ?? SessionClock.now) > 20)) {
            // Once seen to be a translation, they stay one for this song (a stretch of the
            // chorus left in Spanish didn't make them the words: Despacito switched at 3:49).
            if let key = song?.stableKey, translatedCaptionsSong != key, captionsAreATranslation {
                translatedCaptionsSong = key
                print("[Undersong] the video's captions are English, the song isn't: a translation, not the words sung, so the lyrics stay")
            }
            if song == nil || translatedCaptionsSong != song?.stableKey {
                print("[Undersong] the video's captions are flowing and the lyrics don't fit: showing the captions")
                captionsChosenFor = lastScreenTitle
                beginTranscribing()
            }
        }
        for line in readable {
            if lyrics?.language?.isHindustani == true || lyrics?.script != .latin, ScreenTextInterpreter.looksEnglish(line), phase == .following {
                useCaptionTranslation(line)
            } else if phase == .transcribing {
                // No published lyrics: on-screen captions beat what the mic hears.
                lastScreenCaptionAt = SessionClock.now
                holdCaption(line)
            } else {
                screenWords += TextNormalizer.tokens(line).map { HeardWord(text: $0, time: clock) }
            }
        }
    }

    /// The video's caption lines since this song began (the last 120).
    private var songCaptions: [String] = []
    /// The song whose video's captions were found to be a translation (see below).
    private var translatedCaptionsSong: String?

    /// The video's captions are English and the lyrics aren't (YouTube's English track on a
    /// Spanish song): a translation, so they say nothing about whether the lyrics fit.
    private var captionsAreATranslation: Bool {
        guard let lyrics, !lyrics.lines.isEmpty else { return false }
        let sung = lyrics.lines.prefix(40).map(\.text).joined(separator: " ")
        return !ScreenTextInterpreter.looksEnglish(sung) && ScreenTextInterpreter.looksEnglish(songCaptions.joined(separator: " "))
    }

    // MARK: Text that isn't the video's captions

    /// How long each caption text has stayed on screen, and texts that stayed too long to
    /// be a caption (a logo or sticker on the video: "ATTAG YO").
    private var captionSpans: [String: (first: TimeInterval, last: TimeInterval)] = [:]
    private var stickers: Set<String> = []
    private var loggedOwnCaptions: Set<String> = []

    /// Undersong's own floating window read back off the screen (often only a scrap of it,
    /// in the script it shows: "ول د"), or text that never changes.
    private func isOwnTextOrSticker(_ caption: String) -> Bool {
        let key = TextNormalizer.normalize(caption)
        guard key.count >= 2 else { return true }
        if stickers.contains(key) { return true }
        let now = SessionClock.now
        var span: (first: TimeInterval, last: TimeInterval) = captionSpans[key].flatMap { now - $0.last < 4 ? $0 : nil } ?? (first: now, last: now)
        span.last = now
        captionSpans[key] = span
        if captionSpans.count > 300 { captionSpans = captionSpans.filter { now - $0.value.last < 30 } }
        if now - span.first > 10 {
            stickers.insert(key)
            print("[Undersong] \"\(caption.prefix(24))\" has stayed on screen \(Int(now - span.first)) s: part of the picture, not a caption")
            return true
        }
        // The floating window is the only place lyric lines can show over the video.
        var shown: [LyricLine] = []
        if pip.isActive {
            shown = [currentLine, nextLine].compactMap { $0 }
            if let lyrics { shown += lyrics.lines.suffix(4).map(display) }
        }
        let own = (shown.flatMap { [$0.text, $0.translation, $0.transliteration].compactMap { $0 } }
            + [song?.title, waitingTitle, syncNote, statusLine].compactMap { $0 } + Self.ownPhrases)
            .map(TextNormalizer.normalize).filter { !$0.isEmpty }
        let isOwn = own.contains { $0.contains(key) || (key.count >= 8 && TextNormalizer.similarity($0, key) >= 0.8) }
        if isOwn, loggedOwnCaptions.insert(key).inserted {
            print("[Undersong] \"\(caption.prefix(24))\" is UnderSong's own text read back off the screen: not a caption")
        }
        return isOwn
    }

    // MARK: Caption lines, once each

    /// A caption read from the screen, held until it stops changing: the same line is read
    /// again every second or two, often cut short ("…मैं दिल" then "…मैं दिल बोले").
    private var pendingCaption: (text: String, key: String, lastSeen: TimeInterval)?
    /// When the held caption first showed (before it was read further).
    private var pendingCaptionSince: TimeInterval = 0
    private var shownCaptions: [(key: String, at: TimeInterval)] = []

    /// Captions: the video's own captions' recent text, for the language they're in.
    private var captionTextForLanguage = ""
    private var lastCaptionLanguageCheck: TimeInterval = -.infinity

    /// Captions: the language of the video's own captions tells the language spoken, with
    /// no clip heard (an English talk, with Urdu set first, was translated "ur → es" all
    /// through when no clip went online).
    private func noteCaptionLanguage(_ text: String) {
        guard isCaptions, quranFollow == nil else { return }
        captionTextForLanguage = String((captionTextForLanguage + " " + text).suffix(400))
        let now = SessionClock.now
        guard captionTextForLanguage.count >= 40, now - lastCaptionLanguageCheck >= (languageSettled ? 20 : 4) else { return }
        lastCaptionLanguageCheck = now
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(captionTextForLanguage)
        // Urdu or Hindi in English letters reads to the recogniser as Indonesian or Malay (a
        // Roman Urdu talk was translated "id → en"): it's the listener's own of the two.
        if Script.detect(in: captionTextForLanguage) == .latin, SongLanguage.looksLikeRomanHindustani([captionTextForLanguage]) {
            let own = settings.listeningLanguages.first(where: \.isHindustani) ?? .urdu
            let current = spokenLanguage ?? settings.listeningLanguages.first
            if !languageSettled || current?.isHindustani != true {
                languageSettled = true
                print("[Undersong] captions: Urdu or Hindi in English letters: spoken in \(current?.isHindustani == true ? current!.rawValue : own.rawValue)")
                if current?.isHindustani != true { speak(own) } else { updateSinging(at: now) }
            }
            return
        }
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first else { return }
        // "zh-Hans" and the like: the language's own code.
        let code = String(best.key.rawValue.prefix(while: { $0 != "-" }))
        heardLanguage(code, probability: best.value, text: text)
    }

    /// "[संगीत]", "[Music]", "(Applause)", "♪": a caption's sound tag, not words.
    static func isSoundTag(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.range(of: #"^[\[\(♪♫\s]*[^\]\)]{0,24}[\]\)♪♫\s]*$"#, options: .regularExpression) != nil
            && text.first.map({ "[(♪♫".contains($0) }) == true
    }

    private func holdCaption(_ line: String) {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.isSoundTag(text) { return }
        let key = TextNormalizer.normalize(text)
        guard key.count >= 2 else { return }
        noteCaptionLanguage(text)
        let now = SessionClock.now
        if let pending = pendingCaption {
            if pending.key == key || pending.key.hasPrefix(key) {
                pendingCaption?.lastSeen = now
                return
            }
            if key.hasPrefix(pending.key) {
                pendingCaption = (text, key, now)   // the same line, read further
                captionGrewAt = now
                return
            }
            flushCaption()
        }
        pendingCaption = (text, key, now)
        pendingCaptionSince = now
    }

    /// Shows the held caption once it has settled (`settle` seconds unchanged), unless it
    /// was just shown.
    private func flushCaption(ifStableAt now: TimeInterval? = nil, settle: TimeInterval = 1.2) {
        guard let pending = pendingCaption else { return }
        if let now, now - pending.lastSeen < settle { return }
        pendingCaption = nil
        defer { findQuoteInLatinLetters() }
        let now = SessionClock.now
        #if DEBUG
        if now - lastPlayerCaptionAt < 5 || now - lastStripCaptionAt < 5 {
            print(String(format: "[Undersong] caption written out %.2f s after it first showed (live at once)", now - pendingCaptionSince))
        }
        #endif
        // The caption written out last, read further after it settled (a word-by-word
        // caption that paused: "so today we are", then "so today we are going to talk"):
        // its line grows, instead of the caption's start showing twice. Timed from when the
        // caption first showed, not when it settled: a video that stalls buffering holds the
        // caption on screen ("…The Quran says: \"Ma" for 22 s), and its new words were lost.
        if let last = lastFlushedCaption, pendingCaptionSince - last.at < 15, pending.key.hasPrefix(last.key + " "),
           phase == .transcribing, growCaptionLine(last.lineID, from: last.text, to: pending.text) {
            lastFlushedCaption = (pending.key, pending.text, last.lineID, now)
            shownCaptions.append((pending.key, now))
            return
        }
        shownCaptions.removeAll { now - $0.at > 30 }
        let repeated = shownCaptions.contains { $0.key == pending.key || $0.key.hasPrefix(pending.key)
            || TextNormalizer.similarity($0.key, pending.key) >= 0.85 }
        shownCaptions.append((pending.key, now))
        guard !repeated, phase == .transcribing else { return }
        let linesBefore = lyrics?.lines.count ?? 0
        let writtenBefore = lastCaptionLine?.at
        // YouTube's captions in the app's own player are exact: a short line ("In fact, I'm
        // leaving.") isn't dropped as unclear, as a short heard one is in a song.
        appendHeardLine(pending.text, exact: now - lastPlayerCaptionAt < 5, written: true)
        // Where it went: a line of its own, or (captions) the end of the sentence before it.
        if isCaptions, let line = lastCaptionLine, line.at != writtenBefore {
            lastFlushedCaption = (pending.key, pending.text, line.id, now)
        } else if !isCaptions, (lyrics?.lines.count ?? 0) > linesBefore, let id = lyrics?.lines.last?.id {
            lastFlushedCaption = (pending.key, pending.text, id, now)
        }
    }

    /// The caption last written out from the video's captions, and the line it went into.
    private var lastFlushedCaption: (key: String, text: String, lineID: Int, at: TimeInterval)?

    /// The words a caption gained since it was written out (`from` → `to`), added to its
    /// line (the last one), which is translated again.
    private func growCaptionLine(_ id: Int, from old: String, to new: String) -> Bool {
        guard var lyrics, let i = lyrics.lines.indices.last, lyrics.lines[i].id == id else { return false }
        let had = old.split(whereSeparator: \.isWhitespace).count
        let more = new.split(whereSeparator: \.isWhitespace).dropFirst(had).joined(separator: " ")
        guard !more.isEmpty else { return false }
        let language = songLanguage ?? .english
        let before = lyrics.lines[i]
        let letters = ScriptLetters.language(for: before.text + " " + more, said: language, settled: languageSettled)
        // A video's captions, kept as they're written (as when the line was written out).
        var line = LyricLine(id: before.id, start: before.start, text: isCaptions ? CJKSpacing.joined(before.text, CJKSpacing.closed(CaptionPunctuation.native(ScriptLetters.standard(more, for: letters), language: letters))) : before.text + " " + more,
                             translation: before.translation, source: before.source)
        line.transliteration = Self.romanizedLine(line.text, language: language, style: settings.romanizationStyle)
        lyrics.lines[i] = line
        self.lyrics = lyrics
        if isCaptions { lastCaptionLine = (line.id, SessionClock.now) }
        position = .init(lineIndex: line.id, lineProgress: 1, wordIndex: line.words.count - 1)
        translateAtOnce(line.id, added: more, before: before)
        keepCaptions()
        Task { await translate(lines: [line.id]) }
        return true
    }

    // MARK: YouTube's captions in the app's own player

    /// The caption lines showing in the app's own player at their last change, and when
    /// they last changed (see `playerCaption`).
    private var playerCaptionLines: [String] = []
    private var lastPlayerCaptionAt: TimeInterval = -.infinity
    /// A caption from the app's own player settles into its line after this long unchanged
    /// (the words appear one by one as they're said; a pause that long ends a phrase).
    static let playerCaptionSettle: TimeInterval = 0.9
    /// Captions that show whole (an uploader's, a block at a time, never growing): written
    /// out (and translated) this soon after they appear, a block's lines as one. A TED
    /// talk's waited the full 0.9 s, its second line after its first.
    static let wholeCaptionSettle: TimeInterval = 0.15
    /// When a caption last grew word by word (YouTube's automatic captions do).
    private var captionGrewAt: TimeInterval = -.infinity
    /// How long a caption waits unchanged before it's written out: briefly while captions
    /// come whole, longer while they grow word by word.
    private var captionSettle: TimeInterval {
        SessionClock.now - captionGrewAt > 20 && playerCaptionTimes.count + stripCaptionTimes.count >= 3 ? Self.wholeCaptionSettle : Self.playerCaptionSettle
    }

    /// Whether YouTube's own captions in the app's own player are the captions now.
    var playerCaptionsFlowing: Bool { SessionClock.now - lastPlayerCaptionAt < 20 }

    /// The video's own captions are the words: what the mic (or the phone's sound) hears
    /// isn't written out. Captions read off the screen hold it for 10 s; the player's own
    /// for a minute, since a gap in them is the video not speaking (music, a pause), and the
    /// mic then hears only the room (a line from a call nearby was written into a talk).
    /// Before the first caption too, for a while, when the video has captions: a talk's
    /// opening music let the room's talk (a call nearby) in as four lines.
    private var videoCaptionsHoldHeard: Bool {
        let now = SessionClock.now
        return now - lastScreenCaptionAt <= 10 || now - lastPlayerCaptionAt <= 60
            || (lastPlayerCaptionAt == -.infinity && now - playerCaptionTracksAt <= 90)
    }

    /// When the video in the app's own player said it has captions (they show there), or
    /// never: until its first caption, what the mic hears waits too (see above).
    private var playerCaptionTracksAt: TimeInterval = -.infinity

    /// The app's own player: whether the video loaded has captions (YouTube shows them).
    func playerCaptionTracks(_ available: Bool) {
        if !available { playerCaptionTracksAt = -.infinity } else if playerCaptionTracksAt == -.infinity { playerCaptionTracksAt = SessionClock.now }
    }

    /// YouTube's own captions in the app's own player (turned on there), each time they
    /// change. Exactly in time with the speech and spelled as the uploader (or YouTube)
    /// wrote them, in any script. Captions (and UnderSong with no lyrics to show): they're
    /// the lines, and what the mic hears waits, as with captions read off the screen.
    /// UnderSong with lyrics showing: they help line the lyrics up, or translate them.
    func playerCaption(_ text: String, videoTime: Double) {
        guard isActive, quranFollow == nil else { return }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // A line still showing from before (the older line of a two-line caption) isn't new.
        let fresh = lines.filter { !playerCaptionLines.contains($0) }
        playerCaptionLines = lines
        guard !fresh.isEmpty else { return }
        let now = SessionClock.now
        if now - lastPlayerCaptionAt > 30 { print(String(format: "[Undersong] the player's own captions: flowing from %.1f s", videoTime)) }
        // The video jumped (a seek): the caption from before isn't joined to what comes
        // after ("…what does the Quran say next" at 0 s was joined to "albab, these are…"
        // at 183.6 s, the words between never shown). Not when it's the same caption shown
        // again: the player gave 0 s for the caption at 180 s, then showed it again at 180 s,
        // and the line was cut there, mid-clause.
        let freshKey = TextNormalizer.normalize(fresh.joined(separator: " "))
        let shownAgain = [pendingCaption?.key, lastFlushedCaption?.key].contains { $0.map { $0 == freshKey || freshKey.count >= 10 && $0.hasPrefix(freshKey) } ?? false }
        if let last = lastPlayerCaptionVideoTime, isCaptions, phase == .transcribing, !shownAgain,
           abs(videoTime - (last + (now - lastPlayerCaptionAt))) > 10 + 0.5 * (now - lastPlayerCaptionAt) {
            print(String(format: "[Undersong] the video jumped from %.1f s to %.1f s: what comes next starts a line of its own", last, videoTime))
            flushCaption()
            lastCaptionLine = nil
            lastFlushedCaption = nil
        }
        lastPlayerCaptionVideoTime = videoTime
        lastPlayerCaptionAt = now
        playerCaptionTimes.append(now)
        playerCaptionTimes.removeAll { $0 < now - 20 }
        #if DEBUG
        print(String(format: "[Undersong] player caption at %.2f s: %@", videoTime, String(fresh.joined(separator: " / ").prefix(40))))
        #endif
        // UnderSong's own player playing a video no song was named from (nothing to show):
        // its captions are the words, written out as they come.
        // Captions with words: a second within 20 s, or the first once nothing has been
        // named for a few seconds (a talk's first line waited 2.6 s for its second).
        // "[Music]" alone isn't a reason.
        if !isCaptions, embeddedVideo != nil, phase == .listening {
            earlyPlayerCaptions.removeAll { now - $0.at >= 20 }
            let worded = fresh.filter { !Self.isSoundTag($0) }
            if !worded.isEmpty, !earlyPlayerCaptions.isEmpty || now - listeningSince > 5 {
                print("[Undersong] the app's own player: no song named, but the video has captions: showing them")
                beginTranscribing()
                // The captions that came before this one go first ("Good morning" was lost).
                lastScreenCaptionAt = now
                for early in earlyPlayerCaptions { holdCaption(early.line) }
                earlyPlayerCaptions = []
            } else {
                earlyPlayerCaptions += worded.map { ($0, now) }
            }
        }
        if phase == .transcribing {
            lastScreenCaptionAt = now
            // Whole captions: the block's new lines are one caption (one line out, one
            // translation), not a line and then a line added to it.
            if captionSettle == Self.wholeCaptionSettle { holdCaption(fresh.joined(separator: " ")) } else { for line in fresh { holdCaption(line) } }
            updateLivePreview(at: now)
        } else if !isCaptions {
            useCaptions(fresh, clock: now)
        }
    }

    /// When the app's own player's captions changed, over the last 20 s.
    private var playerCaptionTimes: [TimeInterval] = []
    /// Where in the video the player's last caption came.
    private var lastPlayerCaptionVideoTime: Double?
    /// UnderSong: the player's caption lines that came while nothing was showing, written
    /// out once its captions are taken as the words.
    private var earlyPlayerCaptions: [(line: String, at: TimeInterval)] = []

    // MARK: Captions read online

    private var lastCropAt: Double = 0
    private var wantsCaptionCrops = false
    private var captionReadsInFlight = 0

    /// Asks the screen recorder for pictures of the caption strip while they could help:
    /// the listener allows it, the song's script isn't Latin letters (those the iPhone reads
    /// well), a video is on screen, and the lyrics aren't already confirmed.
    private func updateCaptionCrops(language: SongLanguage?) {
        let script = language?.script ?? .latin
        let helps = phase != .following || lyricsCheck != .matched || isRemixVideo || captionsChosenFor == lastScreenTitle
        let want = settings.readCaptionsOnline && CloudConfig.baseURL != nil && isScreenReading && isActive
            && lastScreenTitle != nil && script != .latin && helps && !adShowing
        guard want != wantsCaptionCrops else { return }
        wantsCaptionCrops = want
        SharedStore.defaults.set(want, forKey: "wantsCaptionCrops")
        print("[Undersong] captions online: \(want ? "reading the caption strip online when the iPhone can't" : "off")")
    }

    private func readCaptionsOnline(language: SongLanguage?, seenAt clock: TimeInterval) {
        guard wantsCaptionCrops, captionReadsInFlight < 2,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedStore.appGroup)?
                .appendingPathComponent("caption-crop.jpg"),
              let image = try? Data(contentsOf: url) else { return }
        let hints = [language?.rawValue, "en"].compactMap { $0 } + (language?.isHindustani == true ? ["hi", "ur"] : [])
        captionReadsInFlight += 1
        Task { [weak self] in
            var seen = Set<String>()
            let lines = await CaptionReader.read(image, hints: hints.filter { seen.insert($0).inserted })
            guard let self else { return }
            self.captionReadsInFlight -= 1
            let readable = lines.filter { ScreenTextInterpreter.isReadableCaption($0, language: language) }
            guard !readable.isEmpty, self.wantsCaptionCrops else { return }
            print("[Undersong] screen captions (read online): \(readable)")
            self.captionsSeen = (title: self.lastScreenTitle, at: SessionClock.now)
            self.useCaptions(readable, clock: clock)
        }
    }

    /// YouTube's auto-translated English captions, shown for the line being sung.
    private func useCaptionTranslation(_ text: String) {
        guard phase == .following, var current = lyrics, let p = position, !p.isBreak,
              current.lines.indices.contains(p.lineIndex), let key = song?.stableKey else { return }
        // Only replace a weaker translator's line (better engines win).
        if let engine = songEngines[key], engine <= .youtubeCaptions, current.lines[p.lineIndex].translation != nil { return }
        songEngines[key] = .youtubeCaptions
        current.lines[p.lineIndex].translation = text
        lyrics = current
        songLyrics[key] = current
        medley.updateAnnotations(songKey: key, from: current)
    }

    private var lastFoundSourceName: String?

    /// A remembered copy timed for another cut than the video playing (another listener's
    /// video, or a choice made before the length was known): look again instead.
    private func rememberedCopyIsAnotherCut(_ lyrics: Lyrics) -> Bool {
        guard let have = lyrics.duration, let title = lastScreenTitle, let video = playerDuration, video.title == title,
              (60...600).contains(video.length), abs(have - video.length) > 8,
              MediaTitleParser.versionLabel(title).map(MediaTitleParser.isRearranged) != true,
              !MediaTitleParser.changesSpeed(title) else { return false }
        print("[Undersong] the remembered copy is \(Int(have)) s, this video \(Int(video.length)) s: looking again")
        return true
    }

    /// A community lyrics copy by its LRCLIB id (a remembered copy, a video's timing map):
    /// nil in builds without community lyrics (see `SharedStore.communityLyricsAllowed`).
    private func communityRecord(_ id: Int) async -> Lyrics? {
        guard SharedStore.communityLyricsAllowed else { return nil }
        return try? await LRCLIBClient().lyrics(recordID: id)
    }

    private func fetchCommunityLyrics(_ identity: SongIdentity) async -> Lyrics? {
        // The copy that worked before for this song (here or for other listeners).
        if let remembered = await memory.recall(SongMemoryStore.songKey(identity), shared: settings.shareWhatWorks),
           let id = remembered.recordID, let lyrics = await communityRecord(id), lyrics.isSynced,
           !rememberedCopyIsAnotherCut(lyrics) {
            print("[Undersong] lyrics for \(identity.title): the remembered copy (LRCLIB \(id)), \(lyrics.lines.count) lines")
            lastFoundSourceName = "LRCLIB (remembered)"
            return lyrics
        }
        guard let found = await lyricsFinder.find(identity) else {
            print("[Undersong] no lyrics found for \(identity.title)")
            return nil
        }
        print("[Undersong] lyrics for \(identity.title) from \(found.sourceName): \(found.lyrics.lines.count) lines")
        lastFoundSourceName = found.sourceName
        return found.lyrics
    }

    /// Applies the free-tier rule before showing anything.
    private func gate(_ identity: SongIdentity, then show: @escaping () async -> Void) async {
        let decision = usage.decide(songKey: identity.stableKey,
                                    entitlement: subscriptions.entitlement,
                                    history: historyKeys())
        print("[Undersong] free-tier decision for \(identity.title): \(decision)")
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

    private func present(_ lyrics: Lyrics, for identity: SongIdentity, alreadyTranslated: Bool = false, songTime: TimeInterval? = nil,
                         sourceName: String? = nil) async {
        var lyrics = lyrics
        let sourceKind: LyricsSourceKind = lyrics.source == .audio ? .heard : lyrics.source == .captions ? .captions : lyrics.isSynced ? .synced : .plain
        songSources[identity.stableKey] = (sourceKind, sourceName ?? (alreadyTranslated ? "Saved" : "Lyrics"))
        let firstLines = lyrics.lines.filter { !$0.text.isEmpty }.prefix(2).map { "\($0.start.map { String(format: "%.1f", $0) } ?? "-") \($0.text.prefix(40))" }
        print("[Undersong] lyrics source=\(sourceKind) (\(sourceName ?? "saved")) for \(identity.title): \(lyrics.lines.count) lines, \(lyrics.script), record \(lyrics.recordID.map(String.init) ?? "-") by \(lyrics.recordArtist ?? "-"), \(lyrics.duration.map { "\(Int($0)) s" } ?? "length ?"), first: \(firstLines.joined(separator: " | "))")
        if score.lyricsAfter == nil || songStartedKeyForScore != identity.stableKey {
            if songStartedKeyForScore != identity.stableKey { score = Scorecard(since: max(listeningSince, songBoundaryAt)) }
            songStartedKeyForScore = identity.stableKey
            score.lyricsAfter = SessionClock.now - max(listeningSince, songBoundaryAt)
            score.source = sourceName ?? "saved"
        }
        print("[Undersong] identify: \(String(format: "%.1f", SessionClock.now - max(listeningSince, songBoundaryAt))) s via \(sourceName ?? "saved")"
              + (titleSeen.map { $0.title == lastScreenTitle ? String(format: ", %.1f s after the title was read", SessionClock.now - $0.at) : "" } ?? ""))
        // Lyrics that are the Quran's words (a recitation filed as a song): followed by the
        // Quran's own text instead, ayah by ayah, its surah from what's recited.
        if !isCaptions, let index = quranIndex, lyrics.script.isRightToLeft || lyrics.language == .arabic,
           Self.isRecited(lyrics.lines.map(\.text).filter { !$0.isEmpty }.prefix(6).joined(separator: " "), in: index) {
            followRecitation(because: "the lyrics found for \(identity.title) are the Quran's", title: identity.title)
            return
        }
        var language = lyrics.language ?? Self.language(for: lyrics, preferring: settings.listeningLanguages)
        // Older saves guessed romanised Bollywood lyrics as Spanish; correct that.
        if lyrics.script == .latin, !language.isHindustani,
           Self.language(for: lyrics, preferring: settings.listeningLanguages).isHindustani {
            language = settings.listeningLanguages.first(where: \.isHindustani) ?? .hindi
        }
        lyrics.language = language
        if language != transcriber.language, micPause == nil { transcriber.start(language: language) }
        songLanguage = language

        for i in lyrics.lines.indices where lyrics.lines[i].transliteration == nil {
            let r = Transliterator.romanize(lyrics.lines[i].text, language: language, style: settings.romanizationStyle)
            lyrics.lines[i].transliteration = r.text
        }
        self.lyrics = lyrics
        let key = identity.stableKey
        songLyrics[key] = lyrics
        songIdentities[key] = identity
        medley.activate(songKey: key, lyrics: lyrics, songTime: songTime, atClock: SessionClock.now)
        // A timing shift learned for this copy before: start with it, not from scratch.
        let remembered = lastScreenTitle.flatMap(SongMemoryStore.videoKey).flatMap(memory.local).flatMap { $0.identity.stableKey == key ? $0 : nil }
            ?? memory.local(SongMemoryStore.songKey(identity))
        if let remembered, remembered.recordID == nil || remembered.recordID == lyrics.recordID, abs(remembered.versionOffset) > 0.3 {
            medley.useVersionOffset(remembered.versionOffset, songKey: key)
            print("[Undersong] memory: \(identity.title) lyrics shifted \(String(format: "%+.1f", remembered.versionOffset)) s, as before")
        }
        phase = .following
        shownSince = SessionClock.now
        if settings.liveActivityEnabled { liveActivity.start(song: identity) }
        save(lyrics, for: identity)
        // Even a copy saved as translated may have lines without one (a copy swapped in
        // mid-translation): translateAll only asks for the missing lines.
        _ = alreadyTranslated
        // The video's length may have come before these lyrics: check the copy is its cut.
        Task { [weak self] in await self?.recheckCopyLength() }
        await translateAll()
    }

    private func beginTranscribing() {
        lyrics = Lyrics(lines: [], language: songLanguage, source: .audio)
        phase = .transcribing
        shownSince = SessionClock.now
        if let song, settings.liveActivityEnabled { liveActivity.start(song: song) }
    }

    /// In transcription mode each finished phrase becomes a line ("from audio").
    /// When Whisper last returned real words.
    private var lastCloudTextAt: TimeInterval = -1000
    /// When the newest meaningful word heard online was sung (its own time, on the session clock).
    private var lastVoiceWordAt: TimeInterval = -1000
    /// A remix's own beat (no singing where the lyrics sing): the lyrics are held from here.
    private var remixVoiceBreakAt: TimeInterval?
    /// Where (on the clock) the lyrics were held for it.
    private var remixHeldFrom: TimeInterval?

    private func heardPhrase(_ text: String, at time: TimeInterval) {
        switch phase {
        case .transcribing:
            // Captions on screen are more accurate; skip the mic while they're coming in.
            // So is Whisper: the phone's own recogniser is made for talking, and over music it
            // writes near-misses that read as nonsense. Only use it while Whisper hears nothing.
            guard !videoCaptionsHoldHeard, SessionClock.now - lastCloudTextAt > 20,
                  Self.isMeaningful(text) else { return }
            // Keep trying to name the song from its words (a mashup's next part, say).
            Task { await identifyByWords() }
            appendHeardLine(text)
        case .listening where song == nil && SessionClock.now - listeningSince > 12:
            // Song recognition hasn't named it: try the sung words against the lyrics
            // databases (finds mashup parts and remixes), and only after ~30 s with nothing
            // pending, translate what we hear. Unknown songs never use up the free song.
            Task { await identifyByWords() }
            fallBackToHeardWords(text)
        default:
            break
        }
    }

    /// Nothing has named the song (a remix, a cover, a song no database knows): after
    /// ~30 s, or 60 s while recognition keeps guessing, show and translate the words as
    /// they're sung instead of waiting. Naming carries on meanwhile and switches to the
    /// real lyrics when it finds them.
    private func fallBackToHeardWords(_ text: String, now atOnce: Bool = false) {
        let now = SessionClock.now
        // A mashup with none of its songs ready yet: it moves on quickly, so don't wait as long.
        let wait: TimeInterval = mashupMode && songLyrics.isEmpty && timelineSongs.isEmpty ? 15 : 30
        guard phase == .listening, song == nil, atOnce || now - listeningSince > wait, atOnce || !isIdentifyingByWords || now - listeningSince > 60,
              pendingVerification == nil, Self.isMeaningful(text), !heardBeforeArabic(text) else { return }
        let candidatePending = recentMatches.contains { now - $0.clock < 45 } && tentativeSong != nil
        guard !candidatePending || now - listeningSince > 60 else { return }
        print("[Undersong] no song named after \(Int(now - listeningSince)) s: translating the words as they're sung")
        let stamp = Date.now.formatted(date: .abbreviated, time: .shortened)
        song = SongIdentity(title: mashupMode ? mashupName ?? lastScreenTitle ?? "Mashup heard \(stamp)" : lastScreenTitle.map { MediaTitleParser.parse($0).candidates.first?.title ?? $0 } ?? "Song heard \(stamp)",
                            artist: "Unknown artist")
        tentativeSong = nil
        beginTranscribing()
        appendHeardLine(text)
    }

    /// The words are known to be Arabic, and this was written in another script: heard before
    /// that was known (as Hindi), or by the phone's recogniser still set to another language.
    private func heardBeforeArabic(_ text: String) -> Bool {
        !isCaptions && sungInArabic && !Script.detect(in: text).isRightToLeft
    }

    /// Speech recognition on music sometimes returns English-sounding filler written in
    /// Devanagari ("इफ यू अरे यू"): skip phrases that are mostly such words, or too short.
    static func isMeaningful(_ text: String) -> Bool {
        let words = TextNormalizer.tokens(text)
        guard words.count >= 3 else { return false }
        let filler: Set<String> = ["इफ", "यू", "अरे", "तो", "द", "ऑफ़", "ऑफ", "बी", "डी", "आई", "ओह", "या", "बेबी", "नीड", "ऑन", "इन", "इट"]
        let fillerShare = Double(words.filter { filler.contains($0) }.count) / Double(words.count)
        return fillerShare < 0.4
    }

    private var isIdentifyingByWords = false
    /// The music is a mashup or medley (from its title, or Shazam naming the video).
    private var mashupMode = false
    /// The mashup's own name, when recognition gave one ("Old Songs Mashup").
    private(set) var mashupName: String?
    /// Header text while no song is on screen yet.
    var waitingTitle: String {
        if let tentativeSong { return "\(tentativeSong.title)?" }
        if let mashupName { return "\(mashupName) · finding the song…" }
        return "Listening…"
    }
    private var lastWordsSearch: TimeInterval = 0
    private var lastWordsSkipLog: TimeInterval = 0

    /// Names the song from its sung words (see `LyricsFinder.identify(byWords:)`).
    /// Words Whisper heard in clips sent online (see `CloudSinging`).
    private var cloudWords: [HeardWord] = []
    private let singing = CloudSinging()
    private var unplacedOfflineLogged: String?

    /// Whether to send clips now: allowed, a backend exists, and a song needs naming.
    private func updateSinging(at now: TimeInterval) {
        // Also for the first 30 s of a song, and a clip now and then after, to catch a
        // wrong song early.
        let shown = shownSince.map { now - $0 } ?? .infinity
        // Every half minute after that: the words keep the timing honest (see `correctDriftByWords`).
        let spotCheck = phase == .following && (shown < 30 || Int(now) % 30 < 9)
        // A song found from its title has no position until its words are heard.
        let unplaced = phase == .following && songUnplaced
        // A remix, or a video whose clock isn't the lyrics': only the sung words keep it in time.
        let followsWords = phase == .following && (isRemixVideo || (videoClockUnreliable != nil && videoClockUnreliable == lastScreenTitle))
        // Placed by words alone (no recognition, player time or bar): for the song's first
        // two minutes, or all along for a slowed or sped-up upload, a clip every few seconds
        // so the clock sees the version's speed before it drifts far.
        let wordsOnly = phase == .following && !songUnplaced
            && (medley.activeTracker?.songClock.readings.allSatisfy { !$0.source.isPrecise && $0.source != .progressBar } ?? false)
        let settling = wordsOnly && (shown < 120 || lastScreenTitle.map(MediaTitleParser.changesSpeed) == true)
        // A recitation is followed by its words alone, all along.
        let needsNaming = mashupMode || phase == .transcribing || pendingVerification != nil || spotCheck || unplaced || followsWords || settling
            || (phase == .listening && now - listeningSince > 1.5) || quranFollow != nil
        let wantClips = settings.recogniseSingingOnline && CloudConfig.baseURL != nil && hearing && isActive && needsNaming
        #if DEBUG
        if wantClips != singing.isWanted {
            print("[Undersong] clips \(wantClips ? "on" : "off"): settling \(settling), words only \(wordsOnly), shown \(Int(min(shown, 9999))) s, spot \(spotCheck), unplaced \(unplaced), follows words \(followsWords), hearing \(hearing)")
        }
        #endif
        singing.isWanted = wantClips
        if unplaced, !settings.recogniseSingingOnline, let song, unplacedOfflineLogged != song.stableKey,
           let since = shownSince, now - since > 10 {
            unplacedOfflineLogged = song.stableKey
            print("[Undersong] \(song.title) has no position after 10 s and Recognise singing online is off: only recognition or the video's clock can place it")
        }
        singing.latency = soundLatency
        // Short clips while naming or placing the song (the first words come sooner), longer
        // once it's following (more words per clip, better timing checks).
        singing.clipSeconds = phase == .following && !songUnplaced && !followsWords && quranFollow == nil ? 8 : 5
        // The song's language only when it's one the listener hears, or recognition named the
        // song: a wrong guess ("G", a Japanese song) would make Whisper hear Japanese everywhere.
        var language = settings.listeningLanguages.first
        if let sung = songLanguage, let song,
           settings.listeningLanguages.contains(sung) || (verifiedGroups.contains(Self.songGroup(song)) && wordsNamed?.key != song.stableKey) {
            language = sung
        }
        // UnderSong, no song named: words heard surely as Arabic, twice, are written as Arabic.
        if !isCaptions, sungInArabic, phase != .following { language = .arabic }
        // Captions: the language as it's spoken (Urdu written in Urdu letters, not heard as
        // Hindi and converted, which garbles its spelling), Arabic while the Quran is recited.
        // With a translation read after each ayah, the language it's read in: each ayah is
        // heard again as Arabic, and the translations stay readable for the transcript.
        if isCaptions {
            let spoken = spokenLanguage ?? settings.listeningLanguages.first
            language = quranFollow.map { !$0.waitsBetweenAyahs || spoken == .arabic } == true ? .arabic : spoken
        }
        // UnderSong, no song named yet: a clip now and then heard in whatever language it's
        // in, so a recitation is recognised (it's written in Hindi or Urdu otherwise).
        singing.probesLanguage = isCaptions ? quranFollow == nil : quranIndex != nil && (phase != .following || followsHeardCopy)
        // UnderSong, no song named: the Quran's words heard lately, so each clip is heard as
        // Arabic too, not only the first three (see `heardAsArabic`).
        singing.probesEachClip = !isCaptions && quranFollow == nil && phase != .following
            && quranWordsHeardAt.map { now - $0 < 30 } == true
        // UnderSong: the sound from the moment listening starts goes in the first clip, which
        // goes as soon as it's 4 s long (not 4 s after clips start, 1.5 s in).
        singing.prerollSeconds = !isCaptions && phase == .listening && settings.recogniseSingingOnline
            && CloudConfig.baseURL != nil && hearing && isActive ? 4 : 0
        singing.rehearsQuran = isCaptions
        singing.language = language.map { isCaptions ? $0.rawValue : $0.isHindustani ? "hi" : String($0.speechLocaleIdentifier.prefix(2)) }
        // UnderSong just turned to following a recitation, no card yet: heard as Arabic, not in
        // whatever language a clip sounds like (Scribe wrote al-Mulk's "كل شيء قدير" as
        // "kulli shay'in qadeer.", English).
        // Captions with the spoken language not yet heard: Whisper names it from the first
        // clip (friends talking Turkish while Capiche is set to Urdu), instead of writing it
        // as the set language until two checks 30 s apart agree.
        let recitationJustHeard = isCaptions && quranFollow == nil && recitationFromMusic.map { now - $0 < 30 } == true
        if recitationJustHeard {
            singing.language = SongLanguage.arabic.rawValue
        } else if isCaptions, quranFollow == nil, !languageSettled {
            singing.language = nil
        }
        // Captions keep everything said, quiet voices across a table too.
        singing.keepsEverything = isCaptions
        singing.hearsQuietSpeech = isCaptions
        // Talk is heard in clips that end where the speaker pauses, and a recitation being
        // followed too, in clips of its own length (see `followsRecitation`); when the next
        // surah may begin, its short clips (see `recitationStarting`). (UnderSong's steady 5 s
        // clips while Al-Fatiha's last ayah was followed brought Al-Ikhlas's first words back
        // 10 s after they were recited.)
        singing.cutsAtPauses = isCaptions
        singing.followsRecitation = isCaptions && quranFollow != nil && !singing.recitationStarting
        // Urdu and Hindi sound alike: heard as the one the listener reads (the first of the
        // two in their languages: Urdu on a new phone, which lists Urdu then Hindi).
        // Punjabi is heard as Hindi too: for a listener who reads Punjabi first, either is
        // heard again as Punjabi.
        let reads = settings.listeningLanguages.first { $0 == .urdu || $0 == .hindi || $0 == .punjabi }
        singing.hearsAs = Dictionary(uniqueKeysWithValues: ["hi", "ur"].filter { $0 != reads?.rawValue }.compactMap { code in
            reads.map { (code, $0.rawValue) }
        })
        // A known song that still needs placing, or a remix: give Whisper the song's words.
        // The Quran being recited: its surah's words.
        let promptKey = remixReturnKey ?? (phase == .following && (songUnplaced || isRemixVideo) ? song?.stableKey : nil)
        // A recitation's words are the surah's own: a clip that reads like its word list is
        // the recitation, not the prompt read back.
        singing.checksPromptEcho = quranFollow == nil
        // A talk on the deen: the names and phrases it uses, spelled as they should be, so
        // "Nabi alaihis salaam" isn't heard as a name ("Aslam").
        let vocabulary = isCaptions && religiousTalk ? language.flatMap(IslamicVocabulary.prompt(for:)) : nil
        if let key = promptKey, let words = promptLyrics(key) {
            singing.prompt = words
        } else if isCaptions, quranFollow == nil {
            // Talk: what was just said, then the clip is heard as the next words of it (a
            // name spelled the same way again, a sentence carried on), as Whisper does over a
            // long recording. A clip that only says it again is dropped (`echoes`); one that
            // shares its words isn't taken for the prompt read back.
            let said = (lyrics?.lines.suffix(2) ?? []).map(\.text)
            singing.prompt = TalkPrompt.make(vocabulary: vocabulary, said: said)
            if said.contains(where: { !$0.isEmpty }) { singing.checksPromptEcho = false }
        } else {
            singing.prompt = vocabulary
        }
        // The song or video's name, and the last line heard: context for the listener online.
        singing.songTitle = mashupName ?? lastScreenTitle ?? song.map { "\($0.title) by \($0.artist)" }
        singing.before = phase == .transcribing ? lyrics?.lines.last?.text : nil
    }

    private var promptCache: (key: String, words: String)?

    /// The song's distinct words, most used first, in alphabetical order (so Whisper can't
    /// read them back as a line), up to about 380 characters.
    private func promptLyrics(_ key: String) -> String? {
        if let cached = promptCache, cached.key == key { return cached.words }
        guard let lyrics = songLyrics[key] ?? (song?.stableKey == key ? lyrics : nil), lyrics.source != .audio else { return nil }
        var counts: [String: Int] = [:]
        for line in lyrics.lines { for word in TextNormalizer.tokens(line.text) where word.count >= 2 { counts[word, default: 0] += 1 } }
        var picked: [String] = []
        var length = 0
        for (word, _) in counts.sorted(by: { $0.value > $1.value || $0.value == $1.value && $0.key < $1.key }) {
            if length + word.count + 1 > 380 { break }
            picked.append(word)
            length += word.count + 1
        }
        guard picked.count >= 5 else { return nil }
        let words = picked.sorted().joined(separator: " ")
        promptCache = (key, words)
        return words
    }

    /// Whisper's recent clips (text, start), for guessing titles from the words.
    private var cloudClips: [(text: String, time: TimeInterval)] = []
    private var triedTitleGuesses: [String: TimeInterval] = [:]

    /// Likely titles from the singing: phrases sung more than once (the hook) and each
    /// clip's opening words. Filler ("la la", "hmm") and guesses tried lately are skipped.
    private func titleGuesses(language: SongLanguage?) -> [String] {
        let now = SessionClock.now
        let filler = Self.fillerWords
        func roman(_ t: String) -> [String] {
            TextNormalizer.tokens(Transliterator.romanize(t, language: language, style: .casual).text).filter { $0.count >= 2 || $0 == "o" }
        }
        func usable(_ words: [String]) -> Bool {
            // "kar do kar": a chant going round, not a title.
            let chant = words.count >= 3 && words[0] == words[2] && words[1] != "re"
            return words.count >= 2 && Set(words).count >= 2 && words.contains { !filler.contains($0) } && !chant
        }
        let clips = cloudClips.filter { $0.time >= now - 40 }.map { roman($0.text) }
        var guesses: [String] = []
        // The hook: three words that come back.
        let all = clips.flatMap { $0 }
        var counts: [String: Int] = [:]
        if all.count >= 3 {
            for i in 0...(all.count - 3) {
                let gram = Array(all[i..<(i + 3)])
                if usable(gram) { counts[gram.joined(separator: " "), default: 0] += 1 }
            }
        }
        guesses += counts.filter { $0.value >= 2 }.sorted { $0.value > $1.value }.prefix(2).map(\.key)
        // Opening words of the latest clips.
        for words in clips.suffix(2).reversed() {
            let opening = Array(words.drop { filler.contains($0) }.prefix(3))
            if usable(opening) { guesses.append(opening.joined(separator: " ")) }
        }
        triedTitleGuesses = triedTitleGuesses.filter { now - $0.value < 120 }
        var seen = Set<String>()
        return guesses.filter { triedTitleGuesses[$0] == nil && seen.insert($0).inserted }.prefix(3).map { $0 }
    }

    /// The song a remix left for its own words: back to its lyrics when the singing matches them.
    private var remixReturnKey: String?

    private func identifyByWords(force: Bool = false) async {
        guard !isCaptions else { return }
        let now = SessionClock.now
        // A remix's own part, between lines of the song the title named: not another song.
        if remixReturnKey != nil, isRemixVideo, !force { return }
        // Showing this video's captions because the lyrics found didn't fit it.
        if phase == .transcribing, captionsChosenFor != nil, captionsChosenFor == lastScreenTitle, now - lastScreenCaptionAt < 30 { return }
        guard !isIdentifyingByWords, force || now - lastWordsSearch > 8, settings.useCommunityLyrics else { return }
        let cloud = cloudWords.filter { $0.time >= now - 20 }
        let heard = cloud.isEmpty ? transcriber.window(seconds: 12) : (cloud + transcriber.window(seconds: 12)).sorted { $0.time < $1.time }
        let text = heard.map(\.text).joined(separator: " ")
        guard Self.isMeaningful(text), TextNormalizer.tokens(text).count >= 5 else {
            if now - lastWordsSkipLog > 15 {
                lastWordsSkipLog = now
                print("[Undersong] words search skipped: heard \(TextNormalizer.tokens(text).count) words \"\(text.prefix(60))\"")
            }
            return
        }
        lastWordsSearch = now
        isIdentifyingByWords = true
        defer { isIdentifyingByWords = false }
        let language = songLanguage ?? settings.listeningLanguages.first
        let roman = Transliterator.romanize(text, language: language, style: .casual).text
        // LRCLIB keeps most Bollywood lyrics in English letters: line the heard words up,
        // and search, in that script too.
        let heardRoman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
        let distinct = Self.distinctWords(heardRoman)
        guard distinct >= 6 else {
            if now - lastWordsSkipLog > 15 {
                lastWordsSkipLog = now
                print("[Undersong] words search skipped: only \(distinct) different real words \"\(roman.prefix(60))\"")
            }
            return
        }
        print("[Undersong] identifying by words: \(roman)")
        var found = await matchCandidates(heard: heard, heardRoman: heardRoman)
        if found == nil, CloudConfig.baseURL != nil, settings.recogniseSingingOnline {
            // Ask which songs have these lines, then check each against its real lyrics.
            let suggestions = await SongSuggester.suggest(text: roman, language: language?.rawValue)
            // Two or more of them recitations of one surah (Ya-Sin, its meaning read in English
            // between the ayahs: "Surah Yasin / Holy Quran", "Ya. Sin / Coran"): followed as
            // the Quran.
            if !isCaptions, QuranLibrary.isAvailable, isActive {
                let recited = suggestions.filter(Self.isRecitationTrack).map { ($0, SurahNames.namedInRecitation($0.title)) }
                let counts = Dictionary(recited.flatMap { Set($0.1) }.map { ($0, 1) }, uniquingKeysWith: +)
                if let best = counts.max(by: { $0.value < $1.value }), best.value >= 2,
                   let track = recited.first(where: { $0.1.contains(best.key) })?.0 {
                    recognisedRecitationTitle = track.title
                    titledSurahs = nil
                    followRecitation(because: "songs with these words are recitations of surah \(best.key)", title: track.title)
                    return
                }
            }
            found = await check(suggestions, heard: heard, heardRoman: heardRoman)
        }
        if found == nil {
            // Film songs are usually named after their hook or opening words ("Are Re Are",
            // "Koi Ladki Hai"): try those as titles.
            for guess in titleGuesses(language: language) {
                triedTitleGuesses[guess] = now
                if let hit = await lyricsFinder.check(title: guess, heard: [heardRoman, heard]) {
                    print("[Undersong] title guessed from the words: \"\(guess)\" → \(hit.identity.title) / \(hit.identity.artist), \(Int(hit.confidence * 100))%")
                    found = hit
                    break
                }
            }
        }
        if found == nil {
            // Short runs of words find a song better than a long, partly misheard stretch.
            let tokens = TextNormalizer.tokens(roman).filter { $0.count >= 2 }
            var queries: [String] = []
            var end = tokens.count
            while end >= 5, queries.count < 4 {
                queries.append(tokens[max(0, end - 6)..<end].joined(separator: " "))
                end -= 4
            }
            if tokens.count > 6 { queries.append(tokens.suffix(12).joined(separator: " ")) }
            found = await lyricsFinder.identify(byWords: heardRoman, queries: queries)
        }
        if found == nil, text != roman { found = await lyricsFinder.identify(byWords: heard, queries: [text]) }
        guard let found, phase == .listening || phase == .transcribing || medley.isMashup || mashupMode else { return }
        if conflictsWithTitle(found.identity), isTitleSongShown || SessionClock.now - (titleSong?.at ?? -1000) < 600,
           !(distinct >= 8 && found.confidence >= 0.6) {
            print("[Undersong] words suggest \(found.identity.title) (\(Int(found.confidence * 100))%), but the title says \(titleSong?.identity.title ?? "?"): keeping the title")
            if let t = titleSong, song?.stableKey != t.identity.stableKey, let lyrics = songLyrics[t.identity.stableKey] {
                song = t.identity
                await present(lyrics, for: t.identity, sourceName: "the title")
            }
            return
        }
        // Nothing but the words names it: a few common or misheard words fit many songs.
        if !(distinct >= 8 && found.confidence >= 0.6) && !(found.confidence >= 0.75 && distinct >= 6) {
            print("[Undersong] words suggest \(found.identity.title) (\(Int(found.confidence * 100))%, \(distinct) words): too weak to show")
            return
        }
        print("[Undersong] words matched \(found.identity.title) (\(Int(found.confidence * 100))%)")
        wordsNamed = (found.identity.stableKey, SessionClock.now)
        pendingVerification = nil
        verifiedGroups.insert(Self.songGroup(found.identity))
        let identity = found.identity
        let key = identity.stableKey
        if song?.stableKey == key { return }
        // A song this session already showed (a mashup coming back to it).
        if songLyrics[key] != nil {
            medley.activate(songKey: key, lyrics: songLyrics[key]!, songTime: nil, atClock: SessionClock.now)
            showSong(key, note: true)
            return
        }
        // Keep earlier songs when this is the next part of a mashup.
        if songLyrics.isEmpty {
            medley = MedleyTracker()
            songIdentities = [:]
        }
        song = identity
        songIdentities[key] = identity
        songStartedAt = SessionClock.now
        lastCurrentMatchAt = SessionClock.now
        syncNote = "Recognised from the words being sung"
        await present(found.lyrics, for: identity, sourceName: "LRCLIB (from the words)")
    }

    // MARK: - Mashup song lists (video description or chapters)

    /// Song lists found, by the mashup video's title. Different uploads of a mashup share
    /// songs, and song recognition may name any of them: each one's list and position
    /// says which song is playing.
    private var timelines: [String: MashupTimeline] = [:]
    /// Where each recognised mashup video is: position = clock + offset.
    private var mashupOffsets: [String: (offset: TimeInterval, at: TimeInterval)] = [:]
    private var activeTimelineKey: String?
    private var timelineIndex: Int?
    /// Lyrics found for each listed song, by its normalised title.
    private var timelineSongs: [String: (identity: SongIdentity, lyrics: Lyrics, source: String)] = [:]
    private var timelineMisses: Set<String> = []
    private var timelineLookups: Set<String> = []

    private var mashupTimeline: MashupTimeline? { activeTimelineKey.flatMap { timelines[$0] } }

    private static func timelineKey(_ title: String) -> String { TextNormalizer.normalize(title) }

    /// Song recognition named a mashup video and where in it we are.
    private func heardMashup(_ identity: SongIdentity, songTime: TimeInterval, at now: TimeInterval) {
        let key = Self.timelineKey(identity.title)
        mashupOffsets[key] = (songTime - now, now)
        // Recognition names the mashup by another title than the screen's: a list pasted
        // this session is for the mashup playing.
        if timelines[key] == nil, let pasted = pastedTimeline { timelines[key] = pasted }
        if timelines[key] != nil { activate(timelineKey: key) }
        lookUpTimeline(title: identity.title, artist: identity.artist, url: nil)
    }

    /// Follows the most recently recognised mashup video that has a song list.
    private func activate(timelineKey key: String) {
        guard activeTimelineKey != key else { return }
        // Stay on the current list while its video was recognised more recently.
        if let current = activeTimelineKey, let a = mashupOffsets[current]?.at, let b = mashupOffsets[key]?.at, a > b { return }
        activeTimelineKey = key
        timelineIndex = nil
        print("[Undersong] following the song list of \"\(key)\"")
        followTimeline(at: SessionClock.now)
        Task { await prefetchTimelineSongs() }
    }

    /// Fetches a mashup's song list once per title, then looks up every song's lyrics
    /// ahead of time so each appears the moment its part starts.
    private func lookUpTimeline(title: String, artist: String, url: URL?) {
        let key = Self.timelineKey(title)
        if timelines[key] == nil, let pasted = pastedList(for: key) {
            timelines[key] = pasted
            print("[Undersong] mashup songs: the list pasted for this video before")
            if mashupOffsets[key] != nil { activate(timelineKey: key) } else { Task { await prefetch(pasted, around: 0) } }
            return
        }
        guard timelines[key] == nil, timelineLookups.insert(key + (url.map { "|\($0.absoluteString)" } ?? "")).inserted else { return }
        Task { [weak self] in
            guard let found = await YouTubeTimeline.find(title: title, artist: artist, url: url), let self, self.isActive else { return }
            guard let timeline = found.timeline else {
                // Songs named without times: get them all ready, so the sung words (or
                // song recognition) can pick out each one as it comes.
                print("[Undersong] mashup songs (untimed): \(found.songs.joined(separator: ", "))")
                self.syncNote = "Mashup: \(found.songs.count) songs listed, getting them ready"
                for title in found.songs.prefix(20) { await self.lyrics(for: MashupTimeline.Entry(start: 0, title: title)) }
                return
            }
            self.timelines[key] = timeline
            print("[Undersong] mashup songs: \(timeline.entries.map { "\(Int($0.start))s \($0.title)" }.joined(separator: ", "))")
            self.syncNote = "Mashup: found its list of \(timeline.entries.count) songs"
            if self.mashupOffsets[key] != nil {
                self.activate(timelineKey: key)
            } else {
                // A list from the screen or a shared link, before recognition placed us in
                // that video: get every song ready so the singing can pick it out.
                await self.prefetch(timeline, around: 0)
            }
        }
    }

    private func prefetchTimelineSongs() async {
        guard let timeline = mashupTimeline else { return }
        await prefetch(timeline, around: timelineIndex ?? 0)
    }

    /// Looks up lyrics for a list's songs: the one playing and those after it first.
    private func prefetch(_ timeline: MashupTimeline, around here: Int) async {
        func rank(_ i: Int) -> Int { i >= here ? i - here : 1000 + here - i }
        // Each song once (a mashup comes back to its songs), four at a time.
        var seen = Set<String>()
        let entries = timeline.entries.indices.sorted(by: { rank($0) < rank($1) }).map { timeline.entries[$0] }
            .filter { seen.insert(Self.timelineKey($0.title)).inserted }
        for start in stride(from: 0, to: entries.count, by: 4) {
            guard isActive else { return }
            await withTaskGroup(of: Void.self) { group in
                for entry in entries[start..<min(entries.count, start + 4)] {
                    group.addTask { [weak self] in _ = await self?.lyrics(for: entry) }
                }
            }
        }
    }

    @discardableResult
    private func lyrics(for entry: MashupTimeline.Entry) async -> (identity: SongIdentity, lyrics: Lyrics, source: String)? {
        let key = Self.timelineKey(entry.title)
        if let known = timelineSongs[key] { return known }
        guard !timelineMisses.contains(key) else { return nil }
        guard let (identity, found) = await lyricsFinder.find(candidates: Array(entry.candidates.prefix(3))) else {
            timelineMisses.insert(key)
            print("[Undersong] mashup song \"\(entry.title)\": no lyrics")
            return nil
        }
        let result = (identity, found.lyrics, found.sourceName)
        timelineSongs[key] = result
        // Let alignment recognise it too, if the singing gets there before the list does.
        if songLyrics[identity.stableKey] == nil { medley.add(songKey: identity.stableKey, lyrics: found.lyrics) }
        return result
    }

    /// Switches to the song the mashup video is playing now, by its song list.
    private func followTimeline(at now: TimeInterval) {
        guard let key = activeTimelineKey, let timeline = timelines[key], let offset = mashupOffsets[key]?.offset, isActive,
              let (index, entry) = timeline.entry(at: now + offset), index != timelineIndex else { return }
        timelineIndex = index
        print("[Undersong] mashup at \(Int(now + offset))s: song \(index + 1) of \(timeline.entries.count), \(entry.title)")
        Task { [weak self] in
            guard let self, let found = await self.lyrics(for: entry), self.timelineIndex == index else {
                if let self, self.timelineIndex == index { self.syncNote = "Mashup: now \(entry.title)" }
                return
            }
            let key = found.identity.stableKey
            self.songStartedAt = SessionClock.now
            self.lastCurrentMatchAt = SessionClock.now
            let note = "Mashup: song \(index + 1) of \(timeline.entries.count), \(found.identity.title)"
            if self.song?.stableKey == key, self.phase == .following {
                self.syncNote = note
            } else if self.songLyrics[key] != nil {
                self.medley.activate(songKey: key, lyrics: self.songLyrics[key]!, songTime: nil, atClock: SessionClock.now)
                self.showSong(key, note: false)
                self.syncNote = note
            } else {
                let first = self.song == nil
                self.song = found.identity
                self.songIdentities[key] = found.identity
                self.syncNote = note
                if first {
                    await self.gate(found.identity) { [weak self] in await self?.present(found.lyrics, for: found.identity, sourceName: found.source) }
                } else {
                    await self.present(found.lyrics, for: found.identity, sourceName: found.source)
                }
            }
            Task { await self.prefetchTimelineSongs() }
        }
    }

    /// A title with Spanish or Portuguese accents (ñ, á, ç…) when the listener only plays
    /// South Asian music: romanised Hindi and Urdu titles don't use them.
    private func looksForeign(_ identity: SongIdentity) -> Bool {
        let languages = settings.listeningLanguages
        guard let first = languages.first, first.isHindustani else { return false }
        // With English also listed, only when the singing heard so far is Hindi or Urdu.
        if !languages.allSatisfy(\.isHindustani), !hearsHindustaniSinging { return false }
        let text = identity.title + " " + identity.artist
        if text.range(of: #"[ñáéíóúàèìòùâêîôûãõçü¿¡]"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // South Asian recordings are almost always registered in India or Pakistan.
        if let isrc = identity.isrc?.uppercased(), isrc.count >= 2, !["IN", "PK"].contains(String(isrc.prefix(2))),
           !text.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) || (0x0900...0x0A7F).contains($0.value) }) {
            return true
        }
        return false
    }

    /// Whisper heard Hindi or Urdu words lately (Devanagari or Urdu script), or the song
    /// on screen is in one.
    private var hearsHindustaniSinging: Bool {
        if songLanguage?.isHindustani == true { return true }
        let now = SessionClock.now
        let recent = cloudClips.filter { $0.time >= now - 60 }.map(\.text)
        if recent.contains(where: { text in text.unicodeScalars.filter {
            (0x0600...0x06FF).contains($0.value) || (0x0900...0x097F).contains($0.value) }.count >= 6 }) { return true }
        // Hindi in English letters ("tu mera dil hai").
        let common: Set<String> = ["hai", "hain", "mein", "main", "tu", "tera", "teri", "mera", "meri", "dil", "nahi",
                                   "kya", "ko", "ki", "ka", "se", "jaisi", "jaise", "pyaar", "pyar", "sanam", "yaar"]
        let words = Set(recent.flatMap { TextNormalizer.tokens($0) })
        return words.intersection(common).count >= 3
    }

    /// What the player's clock says about the song's position: the song time minus the
    /// session clock lies in this range. The clock shows whole seconds, so one reading only
    /// says "somewhere in this second"; readings over time narrow that to a fraction.
    private var playerOffset: ClosedRange<TimeInterval>?
    private var playerOffsetSong: String?
    private var lastPlayerSeed: TimeInterval = 0
    private var loggedRemixClock = false
    #if DEBUG
    private var simShownLine = -2
    private var simShownMode = ""
    private var simClockState = ""
    #endif

    // MARK: A remix's own timing, to share with LRCLIB

    /// When each line was sung in the remix playing now (see `VersionTimingRecorder`).
    private var timing = VersionTimingRecorder()
    /// The video whose timing is being written down, and its song (a title read a little
    /// differently now and then is still the same video; a new video starts again).
    private var timingVideo: String?
    private var timingKey: String?
    private var timingLine: Int?

    /// A remix no lyrics site has timed, followed by its words: worth writing down.
    private var isRecordingTiming: Bool {
        guard let title = lastScreenTitle, let key = song?.stableKey, isRemixVideo, isTitleSongShown, !mashupMode else { return false }
        if timingKey != key {
            timingKey = key
            timingVideo = title
            timing = VersionTimingRecorder()
            timingLine = nil
            print("[Undersong] share timing: writing down when each line is sung in \(title.prefix(40))")
        }
        return true
    }

    private func recordTiming(at now: TimeInterval) {
        guard isRecordingTiming, playbackStop == nil, let tracker = medley.activeTracker, tracker.status == .locked,
              let p = tracker.position(atClock: now + syncNudge), let lyricNow = tracker.lyricTime(atClock: now + syncNudge) else { return }
        let index = p.isBreak ? nil : p.lineIndex
        guard index != timingLine else { return }
        timingLine = index
        guard let index, let line = tracker.lyrics.lines[safe: index] else {
            timing.noteGap(at: now)
            return
        }
        // When the line began, not when this tick noticed it.
        let began = line.start.map { now - max(0, lyricNow - $0) / max(tracker.rate, 0.5) } ?? now
        timing.noteLine(line.text, at: began)
    }

    /// What Share would send for the video that just played, when it's good enough to share.
    private func timingToShare() -> LRCLIBPublisher.Submission? {
        // Publishing timed lines to LRCLIB is for builds that use it (test builds only).
        guard SharedStore.communityLyricsAllowed, let title = timingVideo, timingKey == song?.stableKey, let song, let total = playerDuration,
              total.title == title || total.title == lastScreenTitle,
              let lrc = timing.lrc(videoLength: total.length) else { return nil }
        let label = versionLabel ?? "Remix"
        return .init(trackName: "\(LRCLIBClient.cleanTitle(song.title)) (\(label))", artistName: song.artist,
                     albumName: label, duration: total.length, syncedLyrics: lrc)
    }

    /// Sends the timing to LRCLIB: only when the listener taps Share.
    func shareTiming(_ rated: SongToRate) async -> Bool {
        guard let submission = rated.timing else { return false }
        do {
            try await LRCLIBPublisher.publish(submission)
            return true
        } catch {
            print("[Undersong] share timing: not shared (\(error))")
            return false
        }
    }
    /// When the video's own (non-English) captions were last seen, over the last 25 s.
    private var captionTimes: [TimeInterval] = []
    /// The video whose captions were picked over the lyrics found: don't swap back to those.
    private var captionsChosenFor: String?
    private var captionChecks: Set<String> = []
    /// The last exact time read off the player ("1:23"), to check the progress bar against.
    private var lastPlayerTimeReading: (time: TimeInterval, clock: TimeInterval)?
    /// The video (by screen title) whose clock turned out not to be the lyrics' timeline.
    private var videoClockUnreliable: String?
    /// Recognition's last disagreement with the video's clock, to confirm it before giving up on the clock.
    private var clockDisagreement: (error: TimeInterval, at: TimeInterval)?
    private var playerOffsetSettled = false

    /// The video's length from its time label, and the title it was read under.
    private var playerDuration: (length: TimeInterval, title: String?)? {
        didSet {
            guard let now = playerDuration, now.length != oldValue?.length || now.title != oldValue?.title else { return }
            Task { [weak self] in await self?.recheckCopyLength() }
        }
    }
    /// Song and video already checked for a copy timed like the video.
    private var lengthCheckedFor: String?

    /// The lyrics were chosen before the video's length was known (or by a path that
    /// doesn't weigh it): when the copy showing is clearly another cut's length (a 246 s
    /// cover for a 344 s video), look for one timed like this video and switch to it.
    private func recheckCopyLength() async {
        guard let song, let shown = lyrics, shown.isSynced, let have = shown.duration,
              let title = lastScreenTitle, let video = playerDuration, video.title == title,
              (60...600).contains(video.length), abs(have - video.length) > 4,
              MediaTitleParser.versionLabel(title).map(MediaTitleParser.isRearranged) != true,
              !MediaTitleParser.changesSpeed(title), !mashupMode, !medley.isMashup, versionLyricsFor != title,
              embeddedMap == nil else { return }
        let key = song.stableKey + "|" + title
        guard lengthCheckedFor != key else { return }
        lengthCheckedFor = key
        var wanted = song
        wanted.duration = video.length
        guard let found = await lyricsFinder.find(wanted), found.lyrics.isSynced, let length = found.lyrics.duration,
              abs(length - video.length) <= min(5, abs(have - video.length) - 2), found.lyrics.recordID != shown.recordID,
              self.song?.stableKey == song.stableKey, lastScreenTitle == title else {
            print("[Undersong] \(song.title): the lyrics are \(Int(have)) s for a \(Int(video.length)) s video, and no copy is closer")
            return
        }
        print("[Undersong] \(song.title): a copy timed like this video (\(Int(length)) s, LRCLIB \(found.lyrics.recordID.map(String.init) ?? "-")) replaces the \(Int(have)) s one")
        // Another cut has other times: placed again from the next reading.
        medley = MedleyTracker()
        songLyrics = [:]
        await present(found.lyrics, for: song, sourceName: found.sourceName)
    }
    private var videoLengthLookups: Set<String> = []
    private var lastBar: (time: TimeInterval, y: Double, clock: TimeInterval)?
    /// When YouTube's progress bar last moved on, and how much one pixel of it is.
    private var barAdvancedAt: (clock: TimeInterval, slack: TimeInterval)?

    /// Without its time label on screen, the video's length comes from YouTube (the official
    /// API, through Undersong's backend), so the progress bar alone gives the position.
    private func lookUpVideoLength(_ screenTitle: String) {
        guard CloudConfig.baseURL != nil, videoLengthLookups.insert(screenTitle).inserted else { return }
        Task { [weak self] in
            guard let self, let video = await self.lookUpVideo(screenTitle), let length = video.duration, length > 20 else {
                print("[Undersong] video length: not found for \(screenTitle)")
                return
            }
            guard Self.isSameVideo(video.title, shownAs: screenTitle) else {
                print("[Undersong] video length: \(video.title) doesn't look like \(screenTitle)")
                return
            }
            if self.lastScreenTitle == screenTitle { self.videoTitle = (video.title, screenTitle) }
            if self.playerDuration?.title != screenTitle {
                self.playerDuration = (length, screenTitle)
                print("[Undersong] video length \(Int(length)) s from YouTube (\(video.title))")
            }
        }
    }

    /// YouTube lookups by screen title, shared by everything that asks (the version's full
    /// title, the description's credits, the length, captions), so each video costs one.
    private var videoLookups: [String: Task<YouTubeTimeline.Video?, Never>] = [:]

    /// The channel under the video's title, and the title it was seen with.
    private var screenChannel: (name: String, title: String?)?

    private func lookUpVideo(_ screenTitle: String) async -> YouTubeTimeline.Video? {
        var query = screenTitle.replacingOccurrences(of: #"\s*(\.\.\.|…)$"#, with: "", options: .regularExpression)
        // The uploader's name finds the exact upload (a remixer's own channel), not another
        // video with the same song in its title.
        if let channel = screenChannel, channel.title == screenTitle,
           !TextNormalizer.normalize(query).replacingOccurrences(of: " ", with: "")
               .contains(TextNormalizer.normalize(channel.name).replacingOccurrences(of: " ", with: "")) {
            query += " " + channel.name
        }
        if let pending = videoLookups[query] { return await pending.value }
        let task = Task { await YouTubeTimeline.viaBackend(id: nil, query: query) }
        videoLookups[query] = task
        if videoLookups.count > 50, let other = videoLookups.keys.first(where: { $0 != query }) { videoLookups[other] = nil }
        return await task.value
    }

    /// Lyrics the uploader pasted into the description of the video on screen. The
    /// server's cached copy leaves them out, so ask YouTube afresh when it says it did.
    private func descriptionLyrics(for screenTitle: String) async -> Lyrics? {
        guard let video = await lookUpVideo(screenTitle), Self.isSameVideo(video.title, shownAs: screenTitle) else { return nil }
        if let lyrics = DescriptionLyrics.extract(video.description) { return lyrics }
        guard video.lyricsOmitted == true, let full = await YouTubeTimeline.viaBackend(id: video.id, query: "", fresh: true) else { return nil }
        return DescriptionLyrics.extract(full.description)
    }

    /// The screen title is often cut short: the video found must start the same way.
    nonisolated static func isSameVideo(_ found: String, shownAs screenTitle: String) -> Bool {
        let query = screenTitle.replacingOccurrences(of: #"\s*(\.\.\.|…)$"#, with: "", options: .regularExpression)
        // Only words that name the song count: "Vocals Only" is in thousands of video titles.
        let shown = MediaTitleParser.songWords(query), words = Set(TextNormalizer.tokens(found))
        guard !shown.isEmpty else { return false }
        return Double(shown.filter { words.contains($0) }.count) / Double(shown.count) >= 0.7
    }

    // MARK: Captions tip

    /// The video on screen whose uploader added captions, and when it was found to have them.
    private var captionedVideo: (title: String, since: TimeInterval)?
    /// The screen title captions were last seen under, and when.
    private var captionsSeen: (title: String?, at: TimeInterval)?

    /// Asks YouTube once per video whether it has captions, so the listener can be told to
    /// turn them on: they're the exact words as sung, in time.
    private func checkForCaptions(_ screenTitle: String) {
        guard CloudConfig.baseURL != nil, !settings.captionsTipOff else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let video = await self.lookUpVideo(screenTitle), Self.isSameVideo(video.title, shownAs: screenTitle) else {
                print("[Undersong] captions: no YouTube match for \(screenTitle)")
                return
            }
            guard video.captions == true else {
                print("[Undersong] captions: \(video.title) has no captions on YouTube")
                return
            }
            guard self.lastScreenTitle == screenTitle, self.captionedVideo?.title != screenTitle else { return }
            print("[Undersong] captions: \(video.title) has captions on YouTube")
            self.captionedVideo = (title: screenTitle, since: SessionClock.now)
        }
    }

    /// The playing video has captions but none are on screen: tell the listener to turn them on.
    var captionsTip: Bool {
        guard isActive, isScreenReading, !settings.captionsTipOff, !adShowing, playbackStop == nil,
              let video = captionedVideo, video.title == lastScreenTitle else { return false }
        let now = SessionClock.now
        if let seen = captionsSeen, seen.title == video.title || now - seen.at < 30 { return false }
        return now - video.since > 12
    }

    static let captionsTipText = "This video has captions: tap CC in the player for the most accurate lyrics"

    func turnOffCaptionsTip() {
        settings.captionsTipOff = true
        print("[Undersong] captions tip: turned off")
    }

    /// When the last quick bar-only reading came in (see `readQuickBar`).
    private var lastQuickBarAt: TimeInterval = 0
    private var lastQuickBarStamp: Double = 0

    /// The screen recording looks at YouTube's progress bar several times a second, apart
    /// from the slower full text reading: a skip ±10 s shows within half a second.
    private func readQuickBar() {
        guard isScreenReading, embeddedVideo == nil, let data = SharedStore.defaults.data(forKey: SharedStore.Key.screenBar),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let at = body["at"] as? Double, at > lastQuickBarStamp,
              let bar = body["bar"] as? Double, let step = body["barStep"] as? Double, let barY = body["barY"] as? Double else { return }
        lastQuickBarStamp = at
        let age = Date().timeIntervalSince1970 - at
        guard age < 2, UIApplication.shared.applicationState != .active || SimulatedPlay.isOn, !adShowing else { return }
        lastQuickBarAt = SessionClock.now
        useBar(bar, step: step, y: barY, seenAt: SessionClock.now - age)
    }

    /// YouTube's red progress bar, measured to a few pixels. YouTube may only move it once a
    /// second, so a reading can be up to a second old. Only trusted when it was in the same
    /// place last time and moved on with the clock; a jump (a skip) counts once it holds.
    private func useBar(_ bar: Double, step: Double, y barY: Double, seenAt clock: TimeInterval) {
        guard let title = lastScreenTitle, let total = playerDuration, total.title == title else { return }
        let t = bar * total.length, slack = step * total.length
        let steady = lastBar.map { last in
            abs(last.y - barY) < 0.004 && t >= last.time - slack - 0.5 && t <= last.time + (clock - last.clock) + slack + 1.5
        } ?? false
        defer { lastBar = (t, barY, clock) }
        guard steady else {
            if let last = lastBar, abs(t - last.time) > slack + 2 {
                print("[Undersong] progress bar: \(String(format: "%.1f", t)) s, last \(String(format: "%.1f", last.time)) s: a skip? checking the next reading")
            }
            return
        }
        // Still moving: the video plays on, however quiet it is (see `silenceStart`).
        if let last = lastBar, t > last.time + 0.05 { barAdvancedAt = (clock, slack) }
        // The bar's played part is whole pixels: on average half a pixel short.
        if isRecordingTiming { timing.noteVideoClock(t + slack / 2, at: clock - 0.15) }
        if mashupMode, timelines[Self.timelineKey(title)] != nil {
            followMashupVideo(max(0, t - slack)...(t + slack + 1), seenAt: clock, exact: false)
            return
        }
        guard let song, phase == .following, isTitleSongShown else { return }
        // The exact time was just read: the bar adds nothing, and can only disagree.
        if let exact = lastPlayerTimeReading, clock - exact.clock < 5 { return }
        // The exact time read in the last minute, carried on by the clock, is better than
        // the bar: the bar only counts when it shows a real jump (a skip).
        let exactNow = lastPlayerTimeReading.flatMap { clock - $0.clock < 60 ? $0.time + (clock - $0.clock) : nil }
        if let exactNow, abs(t - exactNow) < max(3, slack + 1.5) { return }
        followPlayerTime(max(0, t - slack)...(t + slack + 1), seenAt: clock, song: song, from: "the progress bar")
    }

    /// A mashup with a song list, on screen: the video's own time names the song playing,
    /// so the lyrics switch the moment its part starts (and follow a skip at once).
    private func followMashupVideo(_ shown: ClosedRange<TimeInterval>, seenAt clock: TimeInterval, exact: Bool) {
        guard let title = lastScreenTitle, playbackStop == nil else { return }
        let key = Self.timelineKey(title)
        guard timelines[key] != nil else { return }
        let now = SessionClock.now
        let offset = (shown.lowerBound + shown.upperBound) / 2 - (clock - 0.15)
        if let known = mashupOffsets[key], now - known.at < 120,
           abs(known.offset - offset) < (exact ? 0.6 : max(3, (shown.upperBound - shown.lowerBound) / 2 + 1.5)) {
            // Agrees with what's known: keep the more precise one.
            if exact { mashupOffsets[key] = (offset, now) }
            return
        }
        print("[Undersong] mashup: the video is at \(Int(offset + clock)) s (\(exact ? "the player's time" : "progress bar"))")
        mashupOffsets[key] = (offset, now)
        if activeTimelineKey == key {
            // A skip within the list: pick the song for the new place straight away.
            timelineIndex = timelineIndex.flatMap { i in timelines[key]?.entry(at: now + offset)?.index == i ? i : nil }
            followTimeline(at: now)
        } else {
            activate(timelineKey: key)
        }
    }

    private func followPlayerTime(_ shown: ClosedRange<TimeInterval>, seenAt clock: TimeInterval, song: SongIdentity, from source: String,
                                  frameDelay: TimeInterval = 0.15) {
        let now = SessionClock.now
        // A paused video shows its time standing still: the pause already holds the lyrics
        // there, and they carry on from it.
        guard playbackStop == nil else { return }
        // A remix's clock isn't the original song's: its time would put the lyrics anywhere.
        guard !isRemixVideo, videoClockUnreliable != lastScreenTitle else {
            if !loggedRemixClock { loggedRemixClock = true; print("[Undersong] \(versionLabel ?? "remix"): not following the video's clock, its timing differs from the original's") }
            return
        }
        // Screen frames reach the extension a little after they're shown.
        let shownAt = clock - frameDelay
        let reading = (shown.lowerBound - shownAt)...(shown.upperBound - shownAt)
        var jumped = false
        if playerOffsetSong != song.stableKey { playerOffset = nil; playerOffsetSettled = false; playerOffsetSong = song.stableKey }
        if let known = playerOffset, known.overlaps(reading) {
            playerOffset = max(known.lowerBound, reading.lowerBound)...min(known.upperBound, reading.upperBound)
        } else {
            // First reading, or the video was moved (a seek): start again.
            if playerOffset != nil { print("[Undersong] the player's time jumped: following it"); jumped = true }
            playerOffset = reading
            playerOffsetSettled = false
        }
        guard let range = playerOffset else { return }
        // Song recognition is more precise: only lead while it hasn't matched lately. The
        // video's clock can differ a little from the lyrics' (a longer intro), so after the
        // first placing, only follow it when it moves a lot (a seek) or has narrowed down,
        // and let the sung words fine-tune in between.
        let searching = songUnplaced
        // A skip (±10 s) is followed at once, whatever recognition said before it.
        guard searching || jumped || now - lastCurrentMatchAt > 30 else { return }
        let offset = (range.lowerBound + range.upperBound) / 2
        // A slowed or sped-up upload: the video's time runs at its own speed against the song's.
        let speed = videoRate(for: song)
        if !searching {
            guard jumped || now - lastPlayerSeed > 3, let current = medley.activeTracker?.lyricTime(atClock: now) else { return }
            let gap = abs(current - ((offset + now) * speed + medley.versionOffset(songKey: song.stableKey)))
            let narrowed = range.upperBound - range.lowerBound < 0.3 && !playerOffsetSettled
            guard gap > 2.5 || (narrowed && gap > 0.15) else { return }
            if narrowed { playerOffsetSettled = true }
        }
        lastPlayerSeed = now
        if jumped { lastPlayerJumpAt = now }
        if searching {
            print("[Undersong] placing \(song.title) from \(source): \(Int(shown.lowerBound)) s")
        } else {
            print("[Undersong] \(source): offset known to \(String(format: "%.2f", range.upperBound - range.lowerBound)) s")
        }
        medley.setBaseRate(speed, songKey: song.stableKey, atClock: now)
        medley.seed(songKey: song.stableKey, songTime: (offset + now) * speed, atClock: now,
                    source: source == "the progress bar" ? .progressBar : .playerTime)
    }

    /// Shazam's measure of a version's speed (from how far its pitch is shifted), per song.
    private var heardSpeed: (speed: Double, songKey: String)?
    /// The speed remembered for the video on screen (see `SongMemory.rate`).
    private var rememberedRate: (rate: Double, title: String)?
    private var loggedVideoRate: (rate: Double, song: String)?

    /// How fast this upload plays the song: a slowed one (0.85×) or a sped-up one (1.2×),
    /// from the song's length against the video's ("Slowed + Reverb" in the title), else
    /// from Shazam's pitch measure. 1 for everything else.
    private func videoRate(for song: SongIdentity) -> Double {
        guard let title = lastScreenTitle, MediaTitleParser.changesSpeed(title) else {
            if let heard = heardSpeed, heard.songKey == song.stableKey, (0.7...1.4).contains(heard.speed) { return heard.speed }
            return learnedRate(for: song)
        }
        if let video = playerDuration, video.title == title, video.length > 30,
           let length = lyrics?.duration ?? song.duration, length > 30 {
            let rate = length / video.length
            // Only the way the title says: a "slowed" upload is slower. A ratio the other
            // way means the length is another upload's or the lyrics another cut's.
            let slowed = title.range(of: #"\b(slow|daycore)"#, options: [.regularExpression, .caseInsensitive]) != nil
            let sped = title.range(of: #"\b(sped|speed|nightcore)"#, options: [.regularExpression, .caseInsensitive]) != nil
            let plausible = slowed && !sped ? (0.6...0.97).contains(rate) : sped && !slowed ? (1.03...1.5).contains(rate) : (0.6...1.5).contains(rate)
            if plausible, abs(rate - 1) > 0.03 { return rate }
            // The same length under a title that says slowed or sped up: the length is
            // another upload's (remembered from the original's video), so it says nothing.
            if abs(rate - 1) <= 0.03, !slowed, !sped { return 1 }
        }
        if let remembered = rememberedRate, remembered.title == title { return remembered.rate }
        if let heard = heardSpeed, heard.songKey == song.stableKey, (0.7...1.4).contains(heard.speed) { return heard.speed }
        return learnedRate(for: song)
    }

    /// The speed the singing showed (see `SongClock`), when it clearly isn't 1×.
    private func learnedRate(for song: SongIdentity) -> Double {
        guard medley.activeKey == song.stableKey, let rate = medley.activeTracker?.rate, abs(rate - 1) > 0.03 else { return 1 }
        return rate
    }

    /// Keeps the lyrics moving at the version's speed (see `videoRate`).
    private func applyVideoRate(at now: TimeInterval) {
        guard let song, phase == .following, medley.activeKey == song.stableKey, let tracker = medley.activeTracker else { return }
        let rate = videoRate(for: song)
        guard abs(tracker.baseRate - rate) > 0.001 else { return }
        if loggedVideoRate?.rate != rate || loggedVideoRate?.song != song.stableKey {
            loggedVideoRate = (rate, song.stableKey)
            print("[Undersong] \(song.title) plays at \(String(format: "%.2f", rate))× in this upload: the lyrics follow that speed")
        }
        medley.setBaseRate(rate, songKey: song.stableKey, atClock: now)
        if rate < 0.97 { syncNote = "Slowed version: lyrics slowed to match" } else if rate > 1.03 { syncNote = "Sped-up version: lyrics sped up to match" }
    }

    /// Whether the words heard online in the last 20 s line up with the song on screen.
    private func singingMatchesCurrentSong() -> Bool {
        guard let lyrics, phase == .following else { return false }
        let now = SessionClock.now
        let heard = cloudWords.filter { $0.time >= now - 20 }
        guard heard.count >= 4 else { return false }
        let language = songLanguage ?? settings.listeningLanguages.first
        let roman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
        let aligner = LyricAligner(lyrics: lyrics)
        let best = [aligner.align(roman), aligner.align(heard)].compactMap { $0 }.map(\.confidence).max() ?? 0
        return best >= 0.45
    }

    // MARK: - Checking a recognised song against the singing

    private var lastVerifyCheck: TimeInterval = 0
    /// `early`: started before recognition was sure, so only the words can accept it.
    private var pendingVerification: (group: String, identity: SongIdentity, offset: TimeInterval, speed: Double, artwork: URL?, since: TimeInterval, early: Bool)?
    private var verifiedGroups: Set<String> = []

    /// Songs recognition named that have no lyrics anywhere and that no title backs.
    private var unbackedGroups: Set<String> = []

    /// Whether the title on screen names this song.
    private func titleOnScreenNames(_ identity: SongIdentity) -> Bool {
        guard isScreenReading, let onScreen = lastScreenTitle else { return false }
        let name = TextNormalizer.normalize(LRCLIBClient.cleanTitle(identity.title))
        return name.count >= 3 && TextNormalizer.normalize(onScreen).contains(name)
    }

    private func needsVerification(_ group: String) -> Bool {
        settings.recogniseSingingOnline && CloudConfig.baseURL != nil && !mashupMode && !verifiedGroups.contains(group)
    }

    /// Accepts the pending song once the sung words match its lyrics, drops it when they
    /// clearly don't, and shows it anyway if nobody has sung for a while (an intro).
    private func verifyPending() async {
        guard let p = pendingVerification else { return }
        let now = SessionClock.now
        if candidateLyrics[p.group] == nil { candidateLyrics[p.group] = .some(await lyricsFinder.find(p.identity)?.lyrics) }
        guard pendingVerification?.group == p.group else { return }
        guard let lyrics = candidateLyrics[p.group] ?? nil else {
            // No lyrics to check against: nothing to show either; let the normal path decide.
            // Clear singing over a match with no lyrics anywhere: recognition heard the beat (a
            // remix's library loop, "Focused Riverlight"), not the song being sung.
            let singing = Self.distinctWords(cloudWords.filter { $0.time >= p.since - 15 })
            if p.early || (conflictsWithTitle(p.identity) && isTitleSongShown) || singing >= 5 {
                if singing >= 5 {
                    print("[Undersong] \(p.identity.title): no lyrics, but \(singing) sung words heard: the beat, not the song")
                    rejectedGroups[p.group] = now
                    if let shown = tentativeSong, matchingGroup(for: shown) == p.group { tentativeSong = nil }
                }
                pendingVerification = nil
            } else if titleOnScreenNames(p.identity) {
                accept(p, why: "no lyrics to check, but the title on screen names it")
            } else {
                // Nothing backs it: no lyrics to check the singing against, and no title on
                // screen naming it. Recognition can match a remix's beat or a sample to an
                // unrelated track ("Milane Bulati Ho…" for Hai Mera Dil 2.0 heard through the
                // mic): keep it a guess ("…?"), not the song, and don't remember it.
                print("[Undersong] \(p.identity.title): no lyrics anywhere and no title on screen names it: only a guess")
                unbackedGroups.insert(p.group)
                tentativeSong = looksForeign(p.identity) ? nil : p.identity
                pendingVerification = nil
            }
            return
        }
        let heard = cloudWords.filter { $0.time >= p.since - 10 }
        let language = settings.listeningLanguages.first
        let roman = heard.map { HeardWord(text: Transliterator.romanize($0.text, language: language, style: .casual).text, time: $0.time) }
        let aligner = LyricAligner(lyrics: lyrics)
        let match = [aligner.align(roman), aligner.align(heard)].compactMap { $0 }.max { $0.confidence < $1.confidence }
        let words = heard.reduce(0) { $0 + TextNormalizer.tokens($1.text).count }
        // Against a song the screen's title named, recognition needs the words to clearly
        // agree: on vocals-only and slowed uploads it names look-alikes ("Dhadkan" for
        // "Aaja We Mahiya"), and silence or a missing copy proves nothing.
        let againstTitle = conflictsWithTitle(p.identity) && isTitleSongShown
        let (minWords, minShare) = againstTitle ? (6, 0.6) : (3, 0.4)
        if let match, match.matchedWords >= minWords, match.confidence >= minShare {
            accept(p, why: "\(match.matchedWords) sung words match (\(Int(match.confidence * 100))%)")
        } else if againstTitle {
            if now - p.since > 45 || (words >= 10 && (match?.confidence ?? 0) < 0.4) {
                print("[Undersong] \(p.identity.title) not taken: the title names \(titleSong?.identity.title ?? "another song") and the singing doesn't clearly match")
                rejectedGroups[p.group] = now
                recentMatches.removeAll { $0.group == p.group }
                pendingVerification = nil
                tentativeSong = nil
            }
        } else if playbackChain(p.group) >= 3, !(words >= 10 && (match?.confidence ?? 0) < 0.25) {
            // Recognition heard it three times in step with the clock, and the few words caught
            // over the music don't say otherwise: it's the song. (Through the mic, Baazigar was
            // matched ten times in 27 s while 3 to 5 words a clip proved nothing, and it was
            // never shown: half the mic songs showed nothing at all.)
            accept(p, why: "recognition heard it \(playbackChain(p.group)) times in step, and the \(words) words heard don't disagree")
        } else if p.early {
            // Recognition wasn't sure: never accept or reject on silence; give up after 30 s.
            if now - p.since > 30 { pendingVerification = nil }
        } else if words >= 10, (match?.confidence ?? 0) < 0.25 {
            print("[Undersong] \(p.identity.title) rejected: the singing doesn't match its lyrics (\(words) words heard)")
            rejectedGroups[p.group] = now
            triedScreenTitles = []   // the title on screen may now be tried
            recentMatches.removeAll { $0.group == p.group }
            pendingVerification = nil
            tentativeSong = nil
        } else if now - p.since > 30 {
            accept(p, why: "no clear singing yet")
        }
    }

    private func accept(_ p: (group: String, identity: SongIdentity, offset: TimeInterval, speed: Double, artwork: URL?, since: TimeInterval, early: Bool), why: String) {
        print("[Undersong] verified \(p.identity.title): \(why)")
        verifiedGroups.insert(p.group)
        pendingVerification = nil
        let now = SessionClock.now
        Task { await self.identified(p.identity, songTime: p.offset + now, speed: p.speed, artwork: p.artwork, at: now, viaMic: false) }
    }

    /// The suggested song whose real lyrics best match what was sung, if any matches well.
    private func check(_ songs: [SongIdentity], heard: [HeardWord], heardRoman: [HeardWord]) async -> (identity: SongIdentity, lyrics: Lyrics, confidence: Double)? {
        var best: (identity: SongIdentity, lyrics: Lyrics, confidence: Double)?
        var tried = Set<String>()
        for identity in songs.prefix(6) where tried.insert(TextNormalizer.normalize(identity.title)).inserted {
            let group = Self.songGroup(identity)
            if candidateLyrics[group] == nil { candidateLyrics[group] = .some(await lyricsFinder.find(identity)?.lyrics) }
            if let lyrics = candidateLyrics[group] ?? nil {
                let aligner = LyricAligner(lyrics: lyrics)
                let match = [aligner.align(heardRoman), aligner.align(heard)].compactMap { $0 }.max { $0.confidence < $1.confidence }
                if let match {
                    print("[Undersong] words vs \(identity.title) (suggested): \(match.matchedWords) words, \(Int(match.confidence * 100))%")
                    if match.matchedWords >= 4, match.confidence >= 0.5, match.confidence > (best?.confidence ?? 0) {
                        best = (identity, lyrics, match.confidence)
                    }
                }
            } else {
                print("[Undersong] words vs \(identity.title): no lyrics found")
            }
            if best != nil { break }
            // The suggested artist or film is often wrong, and the title only half right:
            // try every song with a title like it.
            if let found = await lyricsFinder.check(title: identity.title, heard: [heardRoman, heard]) {
                print("[Undersong] words vs songs titled like \(identity.title): \(found.identity.title) / \(found.identity.artist), \(Int(found.confidence * 100))%")
                best = found
                break
            }
        }
        return best
    }

    /// Lyrics of songs recognition suggested, by group, for checking against the words.
    private var candidateLyrics: [String: Lyrics?] = [:]

    /// Checks the heard words against the songs recognition has suggested: when it can't
    /// decide (a mislabelled recording, a mashup), the singing can.
    private func matchCandidates(heard: [HeardWord], heardRoman: [HeardWord]) async -> (identity: SongIdentity, lyrics: Lyrics, confidence: Double)? {
        let now = SessionClock.now
        var candidates: [String: SongIdentity] = [:]
        for m in recentMatches where rejectedGroups[m.group].map({ now - $0 > 300 }) ?? true {
            if let current = song, Self.songGroup(current) == m.group { continue }
            // Prefer the fullest title of each group.
            if (candidates[m.group]?.title.count ?? 0) < m.identity.title.count { candidates[m.group] = m.identity }
        }
        var best: (identity: SongIdentity, lyrics: Lyrics, confidence: Double)?
        for (group, identity) in candidates.prefix(5) {
            if candidateLyrics[group] == nil { candidateLyrics[group] = .some(await lyricsFinder.find(identity)?.lyrics) }
            guard let lyrics = candidateLyrics[group] ?? nil else { continue }
            let aligner = LyricAligner(lyrics: lyrics)
            let match = [aligner.align(heardRoman), aligner.align(heard)].compactMap { $0 }.max { $0.confidence < $1.confidence }
            guard let match else { continue }
            print("[Undersong] words vs \(identity.title): \(match.matchedWords) words, \(Int(match.confidence * 100))%")
            if match.matchedWords >= 4, match.confidence >= 0.5, match.confidence > (best?.confidence ?? 0) {
                best = (identity, lyrics, match.confidence)
            }
        }
        return best
    }

    /// The real lyrics of the songs this could be (a remix's original, a mashup's songs).
    private var lyricsToSnapTo: [Lyrics] {
        var copies = Array(songLyrics.values) + timelineSongs.values.map { $0.lyrics }
        if let key = remixReturnKey, let original = songLyrics[key] { copies.insert(original, at: 0) }
        return copies.filter { $0.source != .audio }
    }

    /// Captions: a clip's words as lines, a new one where the speech paused or a sentence
    /// ended (see `CaptionBreaks`), so a conversation reads turn by turn.
    private func appendCaptions(_ words: [HeardWord]) {
        for (i, part) in CaptionBreaks.split(words).enumerated() {
            guard let first = part.first else { continue }
            // Silence since the last line's last word: someone answering, or a new thought.
            let afterPause = i > 0 || lastCaptionWordAt.map { first.time - $0 >= CaptionBreaks.pause } ?? false
            appendHeardLine(part.map(\.text).joined(separator: " "), startsNewLine: afterPause)
        }
        if let last = words.last?.time { lastCaptionWordAt = last }
    }

    /// Captions: when the last word written out was said.
    private var lastCaptionWordAt: TimeInterval?

    /// Urdu written out in Devanagari, or Hindi in Urdu letters (a recogniser now and then
    /// picks the other script of the same spoken language): in the script of the language
    /// being spoken. The server already asks again when it can; this is the last resort.
    static func inSpokenScript(_ heard: String, language: SongLanguage) -> String {
        let script = Script.detect(in: heard)
        switch (language, script) {
        case (.urdu, .devanagari):
            return ScriptConverter.convert(heard, from: .devanagari, language: .urdu, to: .urdu).text
        case (.hindi, .nastaliq), (.hindi, .arabic):
            return ScriptConverter.convert(heard, from: .nastaliq, language: .hindi, to: .devanagari).text
        default:
            return heard
        }
    }

    /// `exact`: the words as the video's own captions in the app's own player spell them
    /// (not heard, nor read off the screen), so no clarity check. `written`: a video's
    /// captions (in the player or on screen), kept in the script they're written in: an Urdu
    /// talk's Hindi captions turned letter by letter into Urdu letters were misspelled, and
    /// then not translated into Urdu at all. Translated as Hindi, they read as Urdu should.
    private func appendHeardLine(_ heard: String, startsNewLine: Bool = false, exact: Bool = false, written: Bool = false) {
        guard var lyrics, !heardBeforeArabic(heard) else { return }
        // The rest of a quote of the Quran just shown as its ayahs: not again as heard.
        if isCaptions, let quoted = quotedAyahs.last, SessionClock.now - quoted.at < 20, mostlyQuran(heard) {
            print("[Undersong] quran: the rest of the quote heard, already shown as its ayahs")
            return
        }
        defer { keepCaptions() }
        let language = songLanguage ?? .english
        // Captions in Urdu, Arabic or Hindi with the script's own marks ("کیا؟", not "کیا?"),
        // and Urdu's letters only once it's known to be Urdu (see `ScriptLetters.language`).
        let spoken = written ? heard : Self.inSpokenScript(heard, language: language)
        let letters = ScriptLetters.language(for: spoken, said: language, settled: languageSettled)
        let text = isCaptions ? CJKSpacing.closed(CaptionPunctuation.native(ScriptLetters.standard(spoken, for: letters), language: letters)) : heard
        // A line the song really has (a remix singing the original's words): show it as the
        // lyrics spell it, with its translation, instead of the words as misheard.
        let copies = lyricsToSnapTo
        if let match = HeardLineMatcher.match(text, in: copies, language: language)
            ?? HeardLineMatcher.wordMatch(text, in: copies, language: language) {
            let recent = Set(lyrics.lines.suffix(3).map(\.text))
            let fresh = match.lines.filter { !recent.contains($0.text) }
            guard !fresh.isEmpty else { return }
            print("[Undersong] heard line is in the lyrics (\(Int(match.similarity * 100))%): showing the lyric")
            score.snapped += 1
            var untranslated: [Int] = []
            for known in fresh {
                var line = LyricLine(id: lyrics.lines.count, start: nil, text: known.text, translation: known.translation,
                                     transliteration: known.transliteration, source: .audio)
                if line.transliteration == nil {
                    line.transliteration = Script.detect(in: known.text) == .latin ? known.text
                        : Transliterator.romanize(known.text, language: language, style: settings.romanizationStyle).text
                }
                if line.translation == nil { untranslated.append(line.id) }
                lyrics.lines.append(line)
            }
            self.lyrics = lyrics
            if let last = lyrics.lines.last { position = .init(lineIndex: last.id, lineProgress: 1, wordIndex: last.words.count - 1) }
            if !untranslated.isEmpty { Task { await translate(lines: untranslated) } }
            return
        }
        // Over a remix's beat the recogniser often returns scraps, or English it made up:
        // showing and translating those is worse than showing nothing.
        let remix = remixReturnKey != nil
        guard exact || HeardLineMatcher.isClear(text, language: language, minimumWords: remix ? 4 : 3, allowEnglish: !remix, speech: isCaptions) else {
            // Not shown, but it may hold what the next line is about: keep it for the translator.
            if isCaptions { unshownHeard.append((text, SessionClock.now)) }
            print("[Undersong] heard line not clear enough to show: \"\(text.prefix(24))\"")
            score.unclear += 1
            if remix, let last = lyrics.lines.last {
                position = .init(lineIndex: last.id, lineProgress: 1, wordIndex: -1, isBreak: true)
            }
            return
        }
        let key = TextNormalizer.normalize(text)
        if lyrics.lines.suffix(2).contains(where: { TextNormalizer.similarity(TextNormalizer.normalize($0.text), key) >= 0.85 }) { return }
        score.heardShown += 1
        // Something said between ayahs quoted: a quote, not a recitation.
        if !mostlyQuran(text) { quoteRun = (0, 0) }
        let now = SessionClock.now
        if isCaptions, !religiousTalk, IslamicVocabulary.isReligious(text) {
            religiousTalk = true
            print("[Undersong] captions: a talk on the deen, so its names and phrases go to the recogniser")
        }
        func romanized(_ text: String) -> String? { Self.romanizedLine(text, language: language, style: settings.romanizationStyle) }
        // Captions: a sentence the clips cut in two reads as one line. Its first half keeps
        // the English it had until the whole sentence's comes. Clips come every 5 to 8 s; a
        // phrase of the deen cut in two ("…صلی" | "اللہ علیہ وسلم نے…") always joins, or its
        // second half reads as a sentence about someone else. After a pause it's a new line.
        if isCaptions, let last = lyrics.lines.indices.last, let joined = lastCaptionLine, joined.id == last,
           // (Chinese and Japanese, with no spaces and a word in a letter or two: 40 letters.)
           (!startsNewLine && now - joined.at < 12 && !Self.endsSentence(lyrics.lines[last].text)
            && lyrics.lines[last].text.count + text.count < ([.han, .japanese].contains(Script.detect(in: text)) ? 40 : 110)
            // And 20 words at most: Hindi captions have few full stops and short letters, and
            // joined to 110 they made lines of 25 to 30 words, slow to translate and to read.
            // Up to 28 when the line before ends mid-clause ("…Ek lamhe ka" | "gussa…"): cut
            // there, each half was translated with an ending or a start made up.
            && (lyrics.lines[last].text + " " + text).split(whereSeparator: \.isWhitespace).count <= (CaptionBreaks.hangs(lyrics.lines[last].text) ? 28 : 20)
            // Someone answering, or asking ("I'm from Pakistan" | "Are you Pakistani?"): their own line.
            && !(CaptionBreaks.opensTurn(text) && lyrics.lines[last].text.split(whereSeparator: \.isWhitespace).count >= 3))
            || (now - joined.at < 20 && (IslamicVocabulary.cutsPhrase(lyrics.lines[last].text, text)
                                         || IslamicVocabulary.continuesHonorific(text))) {
            let before = lyrics.lines[last]
            // The video's own captions: a word shown again where the caption wrapped, once.
            let added = exact ? CaptionBreaks.withoutRepeat(of: before.text, in: text) : text
            var line = LyricLine(id: before.id, start: nil, text: CJKSpacing.joined(before.text, added), translation: before.translation, source: .audio)
            line.transliteration = romanized(line.text)
            lyrics.lines[last] = line
            self.lyrics = lyrics
            lastCaptionLine = (last, now)
            position = .init(lineIndex: line.id, lineProgress: 1, wordIndex: line.words.count - 1)
            translateAtOnce(line.id, added: heard, before: before)
            Task { await translate(lines: [line.id]) }
            return
        }
        // Captions: a new line after one it didn't fit on, left mid-clause, starts where the
        // clause does ("…and hell" | "with desire, those who…" → "…and hell with desire," |
        // "those who…"; "…of it and would not" | "listen…" → "…of it" | "and would not
        // listen…"), and the line before is translated again. Translated as they came, the
        // first gets an ending made up and the second loses its start.
        var fresh = text
        if isCaptions, !startsNewLine, let last = lyrics.lines.indices.last, let joined = lastCaptionLine, joined.id == last,
           now - joined.at < 20, lyrics.lines[last].note == nil, quotedLines[lyrics.lines[last].id] == nil {
            let before = lyrics.lines[last]
            let parts = CaptionBreaks.rebreak(before.text, exact ? CaptionBreaks.withoutRepeat(of: before.text, in: text) : text)
            if parts.before != before.text {
                print("[Undersong] captions: the line before was left mid-clause, so the lines break where the clause does")
                var line = LyricLine(id: before.id, start: before.start, text: parts.before, translation: before.translation, source: before.source)
                line.transliteration = romanized(line.text)
                lyrics.lines[last] = line
                fresh = parts.next
                Task { await translate(lines: [line.id]) }
                // All of it was the end of the line before's clause: no new line.
                if fresh.isEmpty {
                    self.lyrics = lyrics
                    lastCaptionLine = (last, now)
                    position = .init(lineIndex: line.id, lineProgress: 1, wordIndex: line.words.count - 1)
                    return
                }
            }
        }
        var line = LyricLine(id: lyrics.lines.count, start: nil, text: fresh, source: .audio)
        line.transliteration = romanized(fresh)
        lyrics.lines.append(line)
        self.lyrics = lyrics
        lastCaptionLine = (line.id, now)
        position = .init(lineIndex: line.id, lineProgress: 1, wordIndex: line.words.count - 1)
        translateAtOnce(line.id, added: fresh == text ? heard : fresh)
        Task { await translate(lines: [line.id]) }
    }

    /// A heard line in Latin letters. Already in them (English, Spanish, Urdu written in
    /// English letters) it stays as it is: romanised again it came back a little changed
    /// (its full stop gone), and showed as a second copy of the line under it.
    static func romanizedLine(_ text: String, language: SongLanguage, style: RomanizationStyle) -> String {
        if Script.detect(in: text) == .latin || ScreenTextInterpreter.looksEnglish(text) { return text }
        return Transliterator.romanize(text, language: language, style: style).text
    }

    /// When this captions session began: its transcript's own key.
    private var captionsStartedAt: Date?

    /// Captions are kept as they're written, not only once translated: the app closing,
    /// crashing or losing its connection loses nothing said. (Capiche's Transcripts tab,
    /// UnderSong's library.)
    private func keepCaptions() {
        guard isCaptions, quranFollow == nil, let lyrics, !lyrics.lines.isEmpty, let identity = captionsSong ?? song else { return }
        save(lyrics, for: identity)
    }

    /// Captions: heard text that wasn't clear enough to show, as context for the next lines.
    private var unshownHeard: [(text: String, at: TimeInterval)] = []
    /// Captions: the line last written out, and when, so a sentence's second half joins it.
    private var lastCaptionLine: (id: Int, at: TimeInterval)?
    /// Captions of a talk on the deen: its vocabulary goes to the recogniser.
    private var religiousTalk = false
    /// Captions: what the phone's own recogniser hears right now, ahead of the clearer line
    /// written online (which takes a few seconds): shown faintly until that line arrives.
    private(set) var livePreview: String?
    private var lastPreviewAt: TimeInterval = 0
    /// The live words are only those the line just written out gained (it's read further).
    private var livePreviewExtends = false
    /// The live words' translation, made on the phone as they're said (nil: none yet, or
    /// the languages aren't on the phone). The line they settle into gets it at once.
    private(set) var livePreviewTranslation: String?
    /// The live words last translated on the phone, and their translation.
    private var previewMeaning: (text: String, meaning: String)?
    private var previewTranslatingSince: TimeInterval?
    /// Lines whose translation is the full translator's for the words they have now (by
    /// line id): an instant translation never takes its place.
    private var refinedLineTexts: [Int: String] = [:]
    /// Heard lines: the text each line's translation answered and the meaning shown (by song,
    /// line id and language), so a worse answer for the same words doesn't take its place.
    private var translationShown: [String: (sent: String, meaning: String)] = [:]

    /// Translates the live words on the phone as they come (one at a time: the words said
    /// meanwhile go as soon as it's back), so the translation keeps up with the speaker.
    private func translateLivePreview() {
        guard let preview = livePreview else {
            livePreviewTranslation = nil
            return
        }
        // Other words than those translated (not the same words read further): theirs goes.
        if livePreviewTranslation != nil, let seen = previewMeaning, !preview.hasPrefix(seen.text) { livePreviewTranslation = nil }
        guard settings.showTranslation, quranFollow == nil else { return }
        let started = SessionClock.now
        if let since = previewTranslatingSince, started - since < 3 { return }
        let target = settings.targetLanguage
        guard let source = languageForTranslating(preview, said: lyrics?.language ?? songLanguage, target: target),
              source != target else { return }
        // Only the words a line gained: with the line before them, so they read as its sentence.
        let context = livePreviewExtends ? lyrics?.lines.last?.text : nil
        previewTranslatingSince = started
        Task {
            let lines = await translator.quick(context.map { [$0, preview] } ?? [preview], source: source, target: target)
            previewTranslatingSince = nil
            if let meaning = lines?.last?.trimmingCharacters(in: .whitespacesAndNewlines), !meaning.isEmpty,
               settings.targetLanguage == target {
                previewMeaning = (preview, meaning)
                if let live = livePreview, live.hasPrefix(preview) { livePreviewTranslation = meaning }
                #if DEBUG
                print(String(format: "[Undersong] live words translated on the phone in %.2f s (%d words)",
                             SessionClock.now - started, preview.split(separator: " ").count))
                #endif
            }
            if let live = livePreview, live != preview { translateLivePreview() }
        }
    }

    /// `meaning` without an earlier line's meaning it starts with (nearest first), or nil when
    /// it doesn't start with one, or would be left with almost nothing.
    static func withoutEarlierMeaning(_ meaning: String, before: [String]) -> String? {
        let text = meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        for earlier in before {
            let prior = earlier.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard prior.count >= 12, text.hasPrefix(prior) else { continue }
            let rest = text.dropFirst(prior.count).drop { $0.isWhitespace || $0.isPunctuation }
            return rest.count >= 6 ? String(rest) : nil
        }
        return nil
    }

    /// The language words heard are in, for translating them: the one they're said to be
    /// in, unless that's the language translated into and they aren't written in its script
    /// (an Urdu talk taken for English for a while): then the listener's own, or English for
    /// lines plainly in English (an Urdu talk's English captions, translated into Urdu).
    /// Urdu written in Devanagari (an Urdu talk's Hindi captions) is translated as Hindi, and
    /// Hindi in Urdu letters as Urdu: into Urdu, Hindi captions come back in Urdu's own spelling.
    private func languageForTranslating(_ text: String, said: SongLanguage?, target: SongLanguage) -> SongLanguage? {
        // Plainly English, said to be in a language written in other letters (an English
        // talk's first lines, before its language settled, went "ur → hi").
        if let said, said.script != .latin, target != .english, Script.detect(in: text) == .latin, ScreenTextInterpreter.looksEnglish(text) { return .english }
        // Or plainly another language in English letters (a Spanish talk's first lines went
        // "ur → en"), when it isn't Urdu or Hindi written in them.
        if isCaptions, let said, said.script != .latin, Script.detect(in: text) == .latin, text.split(whereSeparator: \.isWhitespace).count >= 4,
           !SongLanguage.looksLikeRomanHindustani([text]) {
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = SongLanguage.allCases.filter { $0.script == .latin }.map { NLLanguage(rawValue: $0.rawValue) }
            recognizer.processString(text)
            if let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.8,
               let found = SongLanguage(rawValue: String(best.key.rawValue.prefix(while: { $0 != "-" }))), found != target {
                // The recogniser has no Uzbek: it calls it Turkish or Indonesian.
                if found == .turkish || found == .indonesian, SongLanguage.looksUzbek(text), target != .uzbek { return .uzbek }
                return found
            }
        }
        // Arabic or Farsi said to be Urdu (or one taken for the other), in letters Urdu doesn't
        // have alone: an Arabic podcast's first line, asked for as "ur → en", came back garbled.
        // Only until the spoken language settles: after it, Farsi lines were sent as Urdu and
        // Arabic by this.
        if isCaptions, !languageSettled, let said, said == .urdu || said == .persian || said == .arabic,
           [.arabic, .persian].contains(Script.detect(in: text)), text.split(whereSeparator: \.isWhitespace).count >= 4 {
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = [.arabic, .persian, .urdu]
            recognizer.processString(text)
            if let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.8,
               let found = SongLanguage(rawValue: best.key.rawValue), found != said, found != target {
                return found
            }
        }
        guard let said, said == target else { return said }
        // Written in other letters than the language translated into, or with a clause in them.
        let mixed = target.script == .latin ? Script.other(in: text) : nil
        // Or Urdu or Hindi in English letters amid English ("…bas phir baatein vaatein karna
        // shuru kar di humne"): in the one the listener reads.
        if target.script == .latin, mixed == nil, Script.detect(in: text) == .latin, Self.romanHindustaniClause(text) {
            return SongLanguage.written(.hindi, for: settings.listeningLanguages)
        }
        guard Script.detect(in: text) != target.script || mixed != nil else { return said }
        if mixed == .devanagari { return .hindi }
        if said.isHindustani {
            switch Script.detect(in: text) {
            case .devanagari: return .hindi
            case .nastaliq, .arabic: return .urdu
            default: break
            }
        }
        if target != .english, ScreenTextInterpreter.looksEnglish(text) { return .english }
        return settings.listeningLanguages.first { $0 != target }
    }

    /// A line mostly of Urdu or Hindi words in English letters, not English with a few.
    static func romanHindustaniClause(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).count >= 5 && SongLanguage.romanHindustaniShare([text]) >= 0.4
            && !ScreenTextInterpreter.looksEnglish(text)
    }

    /// The live words' phone translation, when it was made for `text` (the words written out).
    private func instantMeaning(for text: String) -> String? {
        guard let seen = previewMeaning, TextNormalizer.normalize(seen.text) == TextNormalizer.normalize(text) else { return nil }
        return seen.meaning
    }

    /// A line just written out (or grown by `added`) has a translation at once: the live
    /// words' one when it was made for these words, else Apple's on the phone (a fraction
    /// of a second). The full translation, online, follows and takes its place.
    private func translateAtOnce(_ id: Int, added: String, before: LyricLine? = nil) {
        guard settings.showTranslation, quranFollow == nil, var lyrics,
              let i = lyrics.lines.firstIndex(where: { $0.id == id }) else { return }
        let target = settings.targetLanguage
        let text = lyrics.lines[i].text
        guard let source = languageForTranslating(text, said: lyrics.language ?? songLanguage, target: target),
              source != target else { return }
        if let meaning = instantMeaning(for: added) {
            lyrics.lines[i].translation = [before?.translation, meaning].compactMap { $0 }.joined(separator: " ")
            self.lyrics = lyrics
            #if DEBUG
            print("[Undersong] line written with the live words' translation (at once)")
            #endif
            return
        }
        let started = SessionClock.now
        Task {
            guard let meaning = await translator.quick([text], source: source, target: target)?.first?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !meaning.isEmpty,
                  settings.targetLanguage == target, refinedLineTexts[id] != text, var current = self.lyrics,
                  let j = current.lines.firstIndex(where: { $0.id == id }), current.lines[j].text == text else { return }
            current.lines[j].translation = meaning
            self.lyrics = current
            #if DEBUG
            print(String(format: "[Undersong] line translated on the phone %.2f s after it was written", SessionClock.now - started))
            #endif
        }
    }

    private func updateLivePreview(at now: TimeInterval) {
        var preview: String?
        var extends = false
        if phase == .transcribing, quranFollow == nil, now - lastScreenCaptionAt <= 10, let pending = pendingCaption,
           !shownCaptions.contains(where: { $0.key == pending.key }) {
            // The video's own caption as it's being said, before it settles into its line
            // (only what it adds, when it's the line just written out read further).
            if let last = lastFlushedCaption, pending.key.hasPrefix(last.key + " "), lyrics?.lines.last?.id == last.lineID {
                let more = pending.text.split(whereSeparator: \.isWhitespace).dropFirst(last.text.split(whereSeparator: \.isWhitespace).count)
                if !more.isEmpty { preview = more.joined(separator: " ") }
                extends = true
            } else {
                preview = pending.text
            }
        } else if phase == .transcribing, quranFollow == nil, hearing, settings.recogniseSingingOnline,
           !videoCaptionsHoldHeard {
            // The words since the last one written online.
            let shownUntil = cloudWords.last?.time ?? -.infinity
            let words = transcriber.window(seconds: 10).filter { $0.time > shownUntil + 0.2 }
            var text = words.suffix(14).map(\.text).joined(separator: " ")
            // The Hindi model hears Urdu and Punjabi: in Latin letters rather than Devanagari.
            if spokenLanguage ?? settings.listeningLanguages.first != .hindi,
               text.unicodeScalars.contains(where: { (0x0900...0x097F).contains($0.value) }) {
                text = Transliterator.romanize(text, language: .hindi, style: .casual).text
            }
            if words.count >= 2, Self.isMeaningful(text) { preview = text }
        }
        if preview != livePreview {
            livePreview = preview
            livePreviewExtends = extends
            translateLivePreview()
        }
    }

    /// Captions: the language the video is spoken in, as Whisper hears it (nil: the
    /// listener's first language), and the last few languages it heard.
    private var spokenLanguage: SongLanguage?
    private var heardLanguages: [SongLanguage] = []
    /// Captions: the spoken language is known from what was heard (not only the one set).
    /// Until then each clip is heard in whatever language Whisper hears in it.
    private var languageSettled = false
    /// When the ta'awwudh or basmala was last heard in captions.
    private var openingHeardAt: TimeInterval?
    /// When the ta'awwudh or basmala was last heard while a surah was being followed: the
    /// next surah may be starting.
    private var nextOpeningHeardAt: TimeInterval?

    /// Whisper heard the captions' clip in `code` ("ur"): a video in another language than
    /// expected is written out in its own language from then on (an English talk for a
    /// listener who set Urdu first). A sure guess is enough; otherwise two in a row.
    /// UnderSong, no song named: a clip of the Quran's words, heard as Arabic, is a recitation.
    /// Short ayahs (Ad-Duha's) fill a clip with two or three words: the last 45 s of clips
    /// heard as Arabic are read together too. True when it's now followed as one.
    /// `asked`: heard as Arabic because it was asked to be (see `CloudSinging.probeLanguage`),
    /// not because it sounded Arabic. Those are read together on their own as well: read with
    /// the others' words, "هو الحي القيوم" and "لا تأخذه سنة ولا نوم" (Ayat al-Kursi, 6 s
    /// apart) went unnoticed, and the recitation was found 5 s later from the next clip.
    /// `timed`: the words with when they were said, when known.
    private func heardAsArabic(_ text: String, asked: Bool = false, timed: [HeardWord] = []) -> Bool {
        guard !isCaptions, phase != .following, let index = quranIndex else { return false }
        // Asked for Arabic, Whisper can still write what it heard in English (a recitation's
        // meaning read out between its ayahs).
        guard Script.detect(in: text).isRightToLeft else { return false }
        let now = SessionClock.now
        if let end = QuranIndex.basmalaEnd(in: timed) { basmalaHeard = (end, now) }
        // The Quran's words in the Quran's order ("الحمد لله رب العالمين" from Al-Fatiha's
        // second clip): each clip is heard as Arabic for the next half minute.
        if !index.recitedWords(OnDeviceSpeechWords.spread(text, from: 0, to: 1)).isEmpty { quranWordsHeardAt = now }
        // The clip's own times: placed by when it came back, Al-Fatiha's 2nd ayah (a Scribe
        // reply 5.3 s after it was sent) went on the card 5 s later than it was recited.
        let step = timed.count > 1 ? (timed[timed.count - 1].time - timed[0].time) / Double(timed.count - 1) : 0.4
        let span = timed.first.map { first in (from: first.time, to: (timed.last?.time ?? first.time) + step) }
        arabicHeard.append((text, now, asked, span))
        arabicHeard.removeAll { $0.at < now - 45 }
        let readings = [text, arabicHeard.filter(\.asked).map(\.text).joined(separator: " "),
                        arabicHeard.suffix(2).map(\.text).joined(separator: " "), arabicHeard.map(\.text).joined(separator: " ")]
        guard readings.contains(where: { Self.isRecited($0, in: index) }) else { return false }
        // What was heard goes on to the recitation's card, so it's placed at once rather than
        // heard afresh. (Each clip took about 5 s, answered a second or two after it ended.)
        let carried = zip(arabicHeard, QuranIndex.withoutRepeatedWords(arabicHeard.map(\.text))).flatMap { clip, kept -> [HeardWord] in
            guard let span = clip.span else {
                return OnDeviceSpeechWords.spread(kept.text, from: clip.at - 6.5 + 5 * kept.from, to: clip.at - 1.5)
            }
            return OnDeviceSpeechWords.spread(kept.text, from: span.from + (span.to - span.from) * kept.from, to: span.to)
        }
        arabicHeard = []
        followRecitation(because: "the words heard are the Quran's", carrying: carried)
        return true
    }

    /// Following only the words heard the last time this song played (no copy online).
    private var followsHeardCopy: Bool { phase == .following && lyrics?.source == .audio }

    /// UnderSong: when clips heard in their own language were surely Arabic, twice within a
    /// minute (and not the Quran).
    private var arabicSungAt: [TimeInterval] = []
    /// UnderSong, no song named: the words are heard and written as Arabic, whatever the
    /// listener's languages (an Arabic song was written out as Hindi heard in Urdu letters).
    private var sungInArabic = false

    private func heardLanguage(_ code: String, probability: Double?, text: String) {
        if !isCaptions {
            guard phase != .following || followsHeardCopy else { return }
            let now = SessionClock.now
            if code == "ar" {
                if heardAsArabic(text) { return }
                guard (probability ?? 0) >= 0.6 else { return }
                arabicSungAt = arabicSungAt.filter { now - $0 < 60 } + [now]
                if arabicSungAt.count >= 2, !sungInArabic {
                    sungInArabic = true
                    print("[Undersong] the words are in Arabic (heard so twice): written as Arabic")
                    songLanguage = .arabic
                    // What was heard the last time this played, in another language (an Arabic
                    // song saved as Hindi heard in Urdu letters, followed again the next time):
                    // heard afresh.
                    if followsHeardCopy, lyrics?.language != .arabic {
                        print("[Undersong] what was heard last time isn't Arabic: hearing it afresh")
                        syncNote = nil
                        beginTranscribing()
                    }
                    if phase == .transcribing { lyrics?.language = .arabic }
                    if transcriber.language != .arabic, micPause == nil { transcriber.start(language: .arabic) }
                    updateSinging(at: now)
                    // No song named: the Arabic words are shown from now, not after the 30 s
                    // wait (two Arabic replies in hand went unshown, then a stale Hindi one was).
                    if phase == .listening { fallBackToHeardWords(text, now: true) }
                }
            } else if (probability ?? 0) >= 0.6 {
                arabicSungAt = []
            }
            return
        }
        guard quranFollow == nil, var heard = SongLanguage(rawValue: code) else { return }
        // Urdu and Hindi sound alike: the one the listener reads.
        let listens = settings.listeningLanguages
        heard = SongLanguage.written(heard, for: listens)
        // Uzbek, tagged as Turkish (or Indonesian): it's the letters that tell.
        if heard == .turkish || heard == .indonesian, SongLanguage.looksUzbek(text), !SongLanguage.looksLikeRomanHindustani([text]) {
            print("[Undersong] captions: a clip said to be \(heard.rawValue) is written as Uzbek")
            heard = .uzbek
        }
        // What the clip came back as tells too: one "in English" written in Devanagari or
        // Urdu letters wasn't English (Scribe, asked for English, wrote an Urdu talk in them
        // for two minutes, all of it left untranslated), nor one "in Urdu" in English letters.
        if text.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }),
           (heard.script == .latin) != (Script.detect(in: text) == .latin) {
            print("[Undersong] captions: a clip said to be \(heard.rawValue) came back in \(Script.detect(in: text).rawValue) letters: not counted")
            return
        }
        // Once settled, only a sure answer counts (a probe of a quiet stretch comes back
        // as "en 49%" or "hu 50%").
        if let probability, probability < (languageSettled ? 0.7 : 0.5) { return }
        // A recitation, whatever one clip sounded like: Whisper sometimes calls a recited
        // clip English. What's been heard of it is words of the Quran.
        if !heard.script.isRightToLeft, let index = quranIndex {
            let lately = cloudWords.filter { $0.time >= SessionClock.now - 15 }
            if Self.distinctWords(lately) >= 4, index.quranicShare(lately) >= 0.6 {
                print("[Undersong] captions: the clip sounded like \(heard.rawValue), but the words are the Quran's")
                return
            }
        }
        heardLanguages = Array((heardLanguages + [heard]).suffix(2))
        let current = spokenLanguage ?? listens.first
        let twice = heardLanguages.count == 2 && heardLanguages.allSatisfy { $0 == heard }
        if !languageSettled {
            // The first clear answer settles it: the set language heard, or another one
            // heard twice in a row. One sure clip of English as a talk began ("You good to
            // go?") had an Urdu talk taken for English, and left untranslated, for its first
            // minute and a half.
            guard heard == current || twice else { return }
            languageSettled = true
            print("[Undersong] captions: spoken in \(heard.rawValue)\(heard == current ? ", as set" : ", not \(current?.rawValue ?? "?")")")
            if heard == current {
                updateSinging(at: SessionClock.now)
                return
            }
        } else {
            guard heard != current else { return }
            // Arabic just after a recitation's opening words: a recitation, not a guess.
            let opened = heard == .arabic && openingHeardAt.map { SessionClock.now - $0 < 60 } == true
            // The language the listener set first, heard fairly surely: back to it at once
            // (an Urdu clip "84%" was passed over, and Urdu taken for English 75 s more).
            let ownLanguage = heard == listens.first && (probability ?? 1) >= 0.6
            if !opened, !twice, !ownLanguage {
                // One sure clip of another language (someone answering in English): each clip
                // is heard in its own language again until one settles it.
                if (probability ?? 0) >= 0.85 {
                    languageSettled = false
                    print("[Undersong] captions: a clip in \(heard.rawValue) amid \(current?.rawValue ?? "?"): hearing each clip's own language again")
                    updateSinging(at: SessionClock.now)
                }
                return
            }
        }
        print("[Undersong] captions: the video is in \(heard.rawValue), not \(current?.rawValue ?? "?")")
        speak(heard)
    }

    /// Captions: `heard` is the language spoken from now on.
    private func speak(_ heard: SongLanguage) {
        spokenLanguage = heard
        songLanguage = heard
        if phase == .transcribing { lyrics?.language = heard }
        if transcriber.language != heard, micPause == nil { transcriber.start(language: heard) }
        updateSinging(at: SessionClock.now)
        // Lines written while the language was taken for the one translated into, left
        // without a translation: translated now.
        if phase == .transcribing, heard != settings.targetLanguage, let lines = lyrics?.lines {
            let untranslated = lines.indices.filter { lines[$0].translation == nil && !lines[$0].text.isEmpty }
            if !untranslated.isEmpty {
                print("[Undersong] captions: translating the \(untranslated.count) lines left untranslated")
                Task { await translate(lines: Array(untranslated.suffix(40))) }
            }
        }
    }

    /// The text ends a sentence (a full stop in any of the scripts heard, or a question).
    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return true }
        return ".?!۔؟।…。？！".contains(last)
    }

    /// Translates what's being sung now first (the next dozen lines), then the rest, so a
    /// new song, or the next part of a mashup, has English on screen within seconds.
    private func translateAll() async {
        guard let lyrics, let key = song?.stableKey else { return }
        let all = Array(lyrics.lines.indices).filter { !lyrics.lines[$0].text.isEmpty && lyrics.lines[$0].translation == nil }
        guard !all.isEmpty else { return }
        let here = medley.activeKey == key ? (medley.position(atClock: SessionClock.now)?.lineIndex ?? 0) : 0
        let soon = all.filter { $0 >= max(0, here - 1) && $0 < here + 12 }
        let later = all.filter { !soon.contains($0) }
        if !soon.isEmpty { await translate(lines: soon) }
        // The listener may have moved on to another song of the mashup meanwhile;
        // translate() writes to the right song either way.
        if !later.isEmpty, song?.stableKey == key { await translate(lines: later) }
    }

    // MARK: Changing the language translated into

    @ObservationIgnored private var retranslating: Task<Void, Never>?

    /// The listener chose another language to translate into, from the lyrics or Settings,
    /// while something plays: the lines being sung change to it within a moment, each old
    /// translation staying until its new one comes (no blank lines), then the rest.
    private func targetLanguageChanged() {
        let target = settings.targetLanguage
        translationError = nil
        retranslating?.cancel()
        // Other songs of a mashup, and the copies a heard line borrows its translation from:
        // translated again when they show.
        for key in Array(songLyrics.keys) where key != song?.stableKey {
            guard let copy = songLyrics[key] else { continue }
            songLyrics[key] = Self.withoutTranslations(copy)
            medley.updateAnnotations(songKey: key, from: songLyrics[key]!)
        }
        for key in Array(timelineSongs.keys) {
            timelineSongs[key]?.lyrics = Self.withoutTranslations(timelineSongs[key]!.lyrics)
        }
        if let before = captionsBeforeQuran { captionsBeforeQuran = Self.withoutTranslations(before) }
        guard isActive, lyrics != nil else { return }
        print("[Undersong] translating into \(target.rawValue) now")
        // A surah followed: its translation in the new language, all at once.
        if let follow = quranFollow {
            retranslating = Task { await fillQuran(surah: follow.surah) }
            return
        }
        retranslating = Task { await translateShown(into: target) }
    }

    /// Translates what's on screen again into `target`: the lines being sung (or, in
    /// captions, the newest) first, then the rest, nearest first.
    private func translateShown(into target: SongLanguage) async {
        guard let lyrics, let key = song?.stableKey else { return }
        let all = lyrics.lines.indices.filter { !lyrics.lines[$0].text.isEmpty }
        guard !all.isEmpty else { return }
        // Into the song's own language: nothing to translate, and the old translations go.
        if lyrics.language == target {
            let plain = Self.withoutTranslations(lyrics)
            self.lyrics = plain
            songLyrics[key] = songLyrics[key].map { _ in plain }
            if lyrics.source != .audio { medley.updateAnnotations(songKey: key, from: plain) }
            return
        }
        let here: Int
        if lyrics.source == .audio || isCaptions {
            here = max(0, (all.last ?? 0) - 8)
        } else {
            here = medley.activeKey == key ? (medley.position(atClock: SessionClock.now)?.lineIndex ?? position?.lineIndex ?? 0) : (position?.lineIndex ?? 0)
        }
        let soon = all.filter { $0 >= max(0, here - 1) && $0 < here + 12 }
        // The rest, those nearest the place first, a few dozen at a time.
        let later = all.filter { !soon.contains($0) }.sorted { abs($0 - here) < abs($1 - here) }
        await translate(lines: soon)
        var left = later[...]
        while !left.isEmpty {
            guard !Task.isCancelled, settings.targetLanguage == target, song?.stableKey == key else { return }
            let batch = Array(left.prefix(40)).sorted()
            left = left.dropFirst(40)
            await translate(lines: batch)
        }
    }

    /// The English each line already has, by its exact words.
    private static func knownTranslations(in copies: [Lyrics]) -> [String: String] {
        var out: [String: String] = [:]
        for copy in copies {
            for line in copy.lines where !line.text.isEmpty && out[line.text] == nil {
                if let translation = line.translation { out[line.text] = translation }
            }
        }
        return out
    }

    /// `plain`: without the lines before as context (asked again after a reply that was a
    /// context line's translation).
    private func translate(lines requested: [Int], plain: Bool = false) async {
        guard let lyrics, let song else { return }
        // The lyrics may have been swapped for another copy (with fewer lines) since these
        // line numbers were picked.
        var indices = requested.filter { lyrics.lines.indices.contains($0) }
        guard !indices.isEmpty else { return }
        let target = settings.targetLanguage
        // Said to be in the language translated into: only lines written in another script
        // (an Urdu talk taken for English for a while) still need it.
        if lyrics.language == target {
            guard lyrics.source == .audio else { return }
            // Or with a clause in other letters (an Urdu question amid English talk, written
            // in Devanagari, was left untranslated).
            indices = indices.filter { Script.detect(in: lyrics.lines[$0].text) != target.script
                || target.script == .latin && (Script.other(in: lyrics.lines[$0].text) != nil || Self.romanHindustaniClause(lyrics.lines[$0].text)) }
            guard !indices.isEmpty else { return }
        }
        let key = song.stableKey
        let source = lyrics.source
        // The same words read the same everywhere: a heard line the song already has (sung
        // again, or a remix singing the original's words) takes the English it has instead
        // of a new wording.
        if source == .audio {
            // Only full translations count (not a line's instant one, made on the phone).
            var refined = lyrics
            for k in refined.lines.indices where refinedLineTexts[refined.lines[k].id] != refined.lines[k].text {
                refined.lines[k].translation = nil
            }
            let known = Self.knownTranslations(in: [refined] + lyricsToSnapTo)
            let reused = indices.filter { (lyrics.lines[$0].translation == nil || refinedLineTexts[lyrics.lines[$0].id] != lyrics.lines[$0].text)
                && known[lyrics.lines[$0].text] != nil }
            if !reused.isEmpty, var current = self.lyrics, current.source == .audio, self.song?.stableKey == key {
                for i in reused where current.lines.indices.contains(i) && current.lines[i].text == lyrics.lines[i].text {
                    current.lines[i].translation = known[lyrics.lines[i].text]
                    refinedLineTexts[current.lines[i].id] = current.lines[i].text
                }
                self.lyrics = current
                indices.removeAll { reused.contains($0) }
                guard !indices.isEmpty else { return }
            }
        }
        isTranslating = true
        defer { isTranslating = false }
        let originalTexts = indices.map { lyrics.lines[$0].text }
        var sourceLanguage = languageForTranslating(originalTexts.joined(separator: " "), said: lyrics.language, target: target)
        var texts = indices.map { textForTranslating(lyrics.lines[$0]) }
        let sent = texts
        // Apple's on-device translator knows Hindi but not Urdu or Punjabi, nor Hindi written
        // in English letters. They're the same spoken language, so without the online service
        // rewrite the lines in Devanagari and translate them as Hindi.
        if let lang = sourceLanguage, lang.isHindustani, !translator.hasCloud, lang != .hindi || lyrics.script != .devanagari {
            texts = ScriptConverter.devanagariForTranslation(originalTexts, from: lyrics.script)
            sourceLanguage = .hindi
        }
        var request = TranslationRequest(song: song, source: sourceLanguage, target: target, lines: texts)
        if source == .audio, !plain, let first = indices.min() {
            // Lines heard as the song plays: the lines before them help the translator make
            // sense of a misheard word.
            request.context = lyrics.lines[max(0, first - 4)..<first].map { textForTranslating($0, context: true) }.filter { !$0.isEmpty }
            request.heard = true
            // Captions: what was said but not shown just before (a half-heard line) still
            // tells the translator who's being spoken of.
            if isCaptions {
                let now = SessionClock.now
                unshownHeard.removeAll { now - $0.at > 30 }
                request.context = Array(((request.context ?? []) + unshownHeard.suffix(2).map(\.text)).suffix(6))
            }
        }
        if isCaptions, source == .audio {
            request.speech = true
            // No notes on a talk: the open model made one up for a line quoting the Quran
            // ("آیت کا مفہوم: …"), which read as an ayah's meaning. Ayahs get theirs from the mushaf.
            request.includeNotes = false
        }
        // Lines that grew: the meaning their earlier words had, so an answer that leaves the
        // line's start out is caught and asked for again (see `TranslationCheck.dropsEarlier`).
        if source == .audio {
            let earlier: [String?] = indices.enumerated().map { n, i in
                guard let shown = translationShown["\(key)#\(lyrics.lines[i].id)#\(target.rawValue)"],
                      shown.sent != sent[n], sent[n].hasPrefix(shown.sent) else { return nil }
                return shown.meaning
            }
            if earlier.contains(where: { $0 != nil }) { request.earlier = earlier }
        }
        print("[Undersong] translating \(texts.count) lines \(sourceLanguage?.rawValue ?? "?") → \(target.rawValue), first: \(texts.first ?? "")")
        let askedAt = SessionClock.now
        do {
            let translated = try await translator.translate(request)
            #if DEBUG
            if source == .audio {
                print(String(format: "[Undersong] full translation of %d lines back in %.2f s (%@)", texts.count, SessionClock.now - askedAt,
                             translator.lastEngine.map { "\($0)" } ?? "?"))
            }
            #endif
            // The listener chose another language while this was on its way: it's translated again.
            guard settings.targetLanguage == target else {
                print("[Undersong] translated \(translated.count) lines into \(target.rawValue), no longer chosen: not shown")
                return
            }
            print("[Undersong] translated \(translated.count) lines\(SimulatedPlay.isOn ? String(format: " at %.1f s", SimulatedPlay.elapsed) : ""), first: \(translated.first?.meaning ?? "")")
            // In a mashup the song may have changed while we waited: write to the right one.
            let onScreen = self.song?.stableKey == key && self.lyrics?.source == source
            guard var current = onScreen ? self.lyrics : songLyrics[key] else { return }
            var askedAgain: [Int] = []
            defer { if !askedAgain.isEmpty { Task { await self.translate(lines: askedAgain, plain: true) } } }
            for t in translated where t.index < indices.count {
                let i = indices[t.index]
                guard current.lines.indices.contains(i) else { continue }
                // Heard lines are asked for again as they change (a quote found in one, its
                // words grown), and answers come back in any order: one for what's no longer
                // sent is left out ("…: \"اولائک…\"" came after "…: (قرآن ۳۹:۱۸)" and took its
                // place), and so is one worse than the meaning shown for the same words. Until
                // a line has an answer for its own words, though, one for its earlier words
                // shows: better than none (a talk's last line had none when it ended).
                let stale = current.lines[i].text != originalTexts[t.index] || (source == .audio && textForTranslating(current.lines[i]) != sent[t.index])
                let shownKey = "\(key)#\(current.lines[i].id)#\(target.rawValue)"
                if stale {
                    let fine = TranslationCheck.problem(meaning: t.meaning, source: sent[t.index], target: target, hadContext: false) == nil
                    // Or the meaning shown for its words now left most of them out, and this one,
                    // for its earlier words, has them: better than the short one.
                    let shown = translationShown[shownKey]
                    let now = textForTranslating(current.lines[i])
                    let better = shown.map { current.lines[i].translation == $0.meaning && now.hasPrefix(sent[t.index])
                        && (Self.lostMost($0.meaning, than: t.meaning, otherFor: sent[t.index], line: now)
                            // Or it answers more of the line than the one shown does (answers come back out of order).
                            || sent[t.index] != $0.sent && sent[t.index].hasPrefix($0.sent)
                                && !TranslationCheck.dropsEarlier(meaning: t.meaning, earlier: $0.meaning)) } ?? false
                    if source == .audio, onScreen, fine, refinedLineTexts[current.lines[i].id] == nil || better {
                        if better {
                            print("[Undersong] translation for line \(i) answers its earlier words, more of them than the one shown has: shown instead")
                            translationShown[shownKey] = (sent[t.index], t.meaning)
                        } else {
                            print("[Undersong] translation for line \(i) answers its earlier words: shown until its own comes")
                        }
                        current.lines[i].translation = t.meaning
                    } else if source == .audio {
                        print("[Undersong] translation for line \(i) answers an earlier request: not shown")
                    }
                    continue
                }
                if source == .audio, let shown = translationShown[shownKey], current.lines[i].translation == shown.meaning {
                    if shown.sent == sent[t.index], Self.worse(t.meaning, than: shown.meaning, for: sent[t.index], target: target) {
                        print("[Undersong] translation for line \(i) is worse than the one shown for the same words: not shown")
                        continue
                    }
                    // The line grew, and its meaning lost most of what its earlier words had: far
                    // fewer words, or (when the line grew only a little) other words altogether.
                    let grewALittle = sent[t.index].hasPrefix(shown.sent) && sent[t.index] != shown.sent
                        && sent[t.index].split(whereSeparator: \.isWhitespace).count * 3 <= shown.sent.split(whereSeparator: \.isWhitespace).count * 4
                    if Self.lostMost(t.meaning, than: shown.meaning, otherFor: shown.sent, line: sent[t.index])
                        || grewALittle && TranslationCheck.dropsEarlier(meaning: t.meaning, earlier: shown.meaning) {
                        print("[Undersong] translation for line \(i) leaves out most of what its earlier words' had: not shown\(plain ? "" : ", asked again on its own")")
                        if !plain { askedAgain.append(i) }
                        continue
                    }
                }
                // Heard lines go with the lines before them as context, and now and then the
                // reply is a context line's translation again ("Actually, what I find is…" for
                // "…actually, you're not often at dinner parties"): kept out.
                // (A short reply can rightly repeat: "Yes." and "Yeah." are both "Sí.")
                let spoken = source == .audio || source == .captions
                if spoken, t.meaning.split(separator: " ").count >= 3,
                   let other = current.lines.first(where: { $0.id != current.lines[i].id && $0.translation == t.meaning && $0.text != current.lines[i].text }) {
                    print("[Undersong] translation for line \(i) is line \(other.id)'s again: not shown\(plain ? "" : ", asked again on its own")")
                    if !plain { askedAgain.append(i) }
                    continue
                }
                var meaning = t.meaning
                // Or the line before's meaning again, then this one's (the open model translated
                // its context too): only this line's own part is kept.
                if spoken, let trimmed = Self.withoutEarlierMeaning(meaning, before: (max(0, i - 3)..<i).reversed().compactMap { current.lines[$0].translation }) {
                    print("[Undersong] translation for line \(i) began with an earlier line's: only its own part kept")
                    meaning = trimmed
                }
                // Or an earlier line's meaning again in other words, with this one's: asked
                // again on its own (no lines before it to carry over).
                let earlier = (max(0, i - 3)..<i).reversed().filter { current.lines[$0].note?.hasPrefix("Quran ") != true }
                    .compactMap { k in current.lines[k].translation.map { (source: current.lines[k].text, meaning: $0) } }
                if spoken, !plain, current.lines[i].note?.hasPrefix("Quran ") != true,
                   let k = TranslationCheck.repeatsEarlier(meaning: meaning, source: current.lines[i].text, earlier: earlier) {
                    print("[Undersong] translation for line \(i) carries an earlier line's meaning again (\(earlier[k].source.prefix(30))…): asked again on its own")
                    askedAgain.append(i)
                    continue
                }
                current.lines[i].translation = meaning
                if source == .audio { translationShown[shownKey] = (sent[t.index], meaning) }
                if onScreen { refinedLineTexts[current.lines[i].id] = current.lines[i].text }
                // A note goes with its translation (one in the language chosen before goes with it).
                let note = t.note?.trimmingCharacters(in: .whitespacesAndNewlines)
                current.lines[i].note = note?.isEmpty == false ? note : nil
                // Prefer the model's transliteration where our rules were guessing.
                // A heard line's transliteration comes back corrected (misheard words fixed).
                // Not for a line already in Latin letters: its "transliteration" is the line
                // again, a little changed ("…in education --" without the dashes), and it
                // showed as a second copy under the line.
                if let tr = t.transliteration, !tr.isEmpty, Script.detect(in: current.lines[i].text) != .latin, source == .audio
                    || Transliterator.romanize(current.lines[i].text, language: current.language, style: settings.romanizationStyle).certainty < 0.8 {
                    current.lines[i].transliteration = tr
                }
            }
            if let engine = translator.lastEngine {
                songEngines[key] = engine
                print("[Undersong] lyrics source=\(songSources[key]?.kind.short ?? "heard") translation source=\(engine)")
            }
            if onScreen { self.lyrics = current }
            if source != .audio {
                songLyrics[key] = current
                medley.updateAnnotations(songKey: key, from: current)
            } else if let originalKey = remixReturnKey, var original = songLyrics[originalKey] {
                // A remix line found in the original's lyrics: the original gets the same
                // English, so it doesn't change wording when the lyrics come back.
                var changed = false
                for t in translated where t.index < indices.count {
                    for j in original.lines.indices where original.lines[j].translation == nil && original.lines[j].text == originalTexts[t.index] {
                        original.lines[j].translation = t.meaning
                        changed = true
                    }
                }
                if changed {
                    songLyrics[originalKey] = original
                    medley.updateAnnotations(songKey: originalKey, from: original)
                }
            }
            translationError = nil
            save(current, for: song)
        } catch {
            print("[Undersong] translation failed: \(error)")
            translationError = error.localizedDescription
        }
    }

    // MARK: - Loop

    private func startLoop() {
        idleLoop?.cancel()
        idleLoop = nil
        pip.setListening(true)
        appAudio.start()
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    #if DEBUG
    /// Test builds: when the last tick ran, to notice the main thread held up.
    private var lastTickAt: TimeInterval = 0
    #endif

    private func tick() {
        let now = SessionClock.now
        #if DEBUG
        // Ticks come every 0.1 s: a longer gap means the main thread was busy.
        if lastTickAt > 0, now - lastTickAt > 0.6 { print(String(format: "[Undersong] main thread held up %.2f s before this tick", now - lastTickAt)) }
        lastTickAt = now
        defer {
            let took = SessionClock.now - now
            if took > 0.25 { print(String(format: "[Undersong] a tick took %.2f s (phase \(phase))", took)) }
        }
        #endif
        if isCaptions {
            singing.sendHeldTalk(at: now)
            singing.passOverdue()
        }
        if let p = pendingVerification, now - lastVerifyCheck > 2 {
            lastVerifyCheck = now
            if rejectedGroups[p.group] == nil || now - p.since < 60 { Task { await verifyPending() } }
        }

        // While the mic is taken (a call), keep the lyrics on their timing, follow Apple
        // Music if it's playing, and quietly check every few seconds for the mic.
        updateAdState()
        updateMicTrial(at: now)
        updatePlayback(at: now)
        updateRemixVoiceBreak(at: now)
        let phoneSound = appAudio.isFeeding
        if phoneSound != hearsPhoneSound {
            hearsPhoneSound = phoneSound
            // On a call the speech recognizer was stopped with the mic: it needs no mic, so
            // let it hear the phone's sound too.
            if phoneSound, micPause != nil, let language = songLanguage { transcriber.start(language: language) }
            print("[Undersong] listening to \(phoneSound ? "the phone's own sound" : "the mic")\(micPause == .onCall ? " (on a call)" : "")")
        }
        if micPause != nil {
            // During a call the mic comes back when it ends (CallKit says so): don't keep asking.
            if now - lastMicRetry > (micPause == .onCall && calls.isOnCall ? 30 : 4) { resumeMic() }
            if now - lastAppleMusicSync > 5 { lastAppleMusicSync = now; Task { await syncWithAppleMusic() } }
        }

        // No song yet, or a mashup: keep trying to name what's sung from its words.
        if hearing, (phase == .listening && now - listeningSince > 12) || mashupMode || phase == .transcribing {
            Task { await identifyByWords() }
        }

        #if DEBUG
        // A simulated play: which lyric line shows when, against the test sound's clock.
        if SimulatedPlay.isOn || embeddedVideo != nil {
            let shown = phase == .following ? (position.flatMap { $0.isBreak ? nil : $0.lineIndex } ?? -1) : -1
            let mode = phase == .following ? "lyrics" : phase == .transcribing ? "heard" : "\(phase)"
            if shown != simShownLine || mode != simShownMode {
                simShownLine = shown
                simShownMode = mode
                // In the app's own player, the video's time (the player's last reading, carried on).
                let at = SimulatedPlay.isOn ? SimulatedPlay.elapsed
                    : embeddedPausedAt == nil ? (lastPlayerTimeReading.map { $0.0 + (now - $0.1) } ?? -1) : (lastPlayerTimeReading?.0 ?? -1)
                print("[Undersong] sim line: \(shown) at \(String(format: "%.2f", at)) s (\(mode))")
            }
            // The song clock's state whenever it changes: readings dropping to one is a jump.
            if let clock = medley.activeTracker?.songClock {
                let span = (clock.readings.map(\.clock).max() ?? 0) - (clock.readings.map(\.clock).min() ?? 0)
                let state = "\(clock.readings.count) readings over \(Int(span)) s, rate \(String(format: "%.3f", clock.rate)) (base \(String(format: "%.3f", clock.baseRate)))"
                    + ", sources \(Set(clock.readings.map(\.source.rawValue)).sorted().joined(separator: "+"))"
                if state != simClockState {
                    simClockState = state
                    print("[Undersong] clock: \(state)")
                }
            }
        }
        #endif
        // The screen: text readings come about once a second, quick bar readings several
        // times a second. Picked up as they arrive.
        if now - lastScreenCheck > 0.25 {
            lastScreenCheck = now
            readScreen()
            readQuickBar()
        }
        updateCaptionStrip()
        readCaptionStrip()
        // YouTube's captions in the app's own player, or the caption strip read several times
        // a second: a caption is written out as soon as it has settled, not at the next
        // once-a-second check.
        if now - lastPlayerCaptionAt < 5 || now - lastStripCaptionAt < 5 { flushCaption(ifStableAt: now, settle: captionSettle) }
        if now - lastTitleHintCheck > 1 {
            scoreTick(at: now)
            lastTitleHintCheck = now
            checkTitleHint()
            flushCaption(ifStableAt: now)
            followTimeline(at: now)
            applyVideoRate(at: now)
            updateSinging(at: now)
            updateReadout(at: now)
        }

        // Captions: a recitation of the Quran is followed ayah by ayah.
        if isCaptions, hearing, now - lastQuranCheck > 2 {
            lastQuranCheck = now
            followQuran(at: now)
        }
        // UnderSong after a recitation (or what only seemed one): back to the music.
        if let since = recitationFromMusic, quranFollow == nil, !switchingMode,
           now - (quranLeft?.at ?? since) > (quranLeft == nil ? 90 : 60) {
            print("[Undersong] no recitation followed for a while: listening for songs again")
            switchMode(captions: false, title: nil)
        }
        // Live words keep up with the speech (the recogniser's words, or the video's caption).
        if isCaptions || now - lastScreenCaptionAt <= 10, now - lastPreviewAt > 0.15 {
            lastPreviewAt = now
            updateLivePreview(at: now)
        }

        // Every 3 s, check the lyrics against what is actually being sung. With a mashup
        // this also notices when the singing moves to another song.
        if hearing, !medley.trackers.isEmpty, now - lastIngest > 3 {
            lastIngest = now
            placeByWords()
            returnFromRemixPart()
            switch medley.ingest(heardWindow(), atClock: now) {
            case .following(let key) where phase == .transcribing && key == remixReturnKey,
                 .jumped(let key, _) where phase == .transcribing && key == remixReturnKey:
                // The remix is back to words the original song has: show its lines again.
                print("[Undersong] remix: the singing is back on \(song?.title ?? "the song")'s lyrics")
                remixReturnKey = nil
                showSong(key, note: false)
                syncNote = nil
            // A placed map knows the remix's own parts (its beats): no guessing from the words.
            case .unknownSegment where phase == .following && isRemixVideo && placedListenMap == nil && embeddedMap == nil && Self.distinctWords(heardWindow()) >= 8:
                // A remix sings its own parts (new verses, a rap, a different order): while the
                // singing isn't in the original's lyrics, show and translate what's sung, and go
                // back to the lyrics as soon as it matches them again.
                print("[Undersong] remix: these words aren't in \(song?.title ?? "the original")'s lyrics: showing what's sung")
                remixReturnKey = song?.stableKey
                if isRecordingTiming { timing.noteGap(at: now) }
                beginTranscribing()
                return
            case .switched(_, let to):
                songStartedAt = now
                showSong(to, note: true)
            case .jumped(_, let by) where phase == .following:
                syncNote = by > 0 ? "Skipped ahead: a shorter edit of the song" : "Jumped back: a part sung again"
            case .unknownSegment where followsHeardCopy && Self.distinctWords(heardWindow()) >= 8:
                // Only what was heard the last time it played (misheard, maybe, or written in
                // the wrong language), and clear singing now doesn't fit it: heard afresh.
                print("[Undersong] the singing doesn't fit what was heard last time: hearing it afresh")
                syncNote = nil
                beginTranscribing()
                return
            case .unknownSegment where phase == .following && isTitleSongShown:
                // A title on screen (or shared) named this song: the intro's backing vocals
                // or a few unclear words don't outweigh it.
                if now - lastTitleTrustLog > 20 {
                    lastTitleTrustLog = now
                    let heard = heardWindow()
                    let score = medley.activeTracker?.score(heard)?.confidence ?? 0
                    print("[Undersong] singing doesn't match yet (best \(Int(score * 100))%), but the title named \(song?.title ?? "?"): keeping it")
                    // Clear singing that still doesn't fit: these may be another version's
                    // lyrics (Part 1 / Part 2, film / album). Try the others with this title.
                    if Self.distinctWords(heard) >= 8, let song { Task { await tryOtherVersions(of: song) } }
                }
            case .unknownSegment where phase == .following && recognitionConfirmsCurrent:
                // Recognition keeps naming this song, so it's the lyrics copy that's wrong
                // (a jukebox file, another version): look for a copy that fits the singing.
                if now - lastTitleTrustLog > 20 {
                    lastTitleTrustLog = now
                    print("[Undersong] singing doesn't fit these lyrics, but recognition keeps naming \(song?.title ?? "?"): looking for a better copy")
                    if Self.distinctWords(heardWindow()) >= 8, let song { Task { await tryOtherVersions(of: song) } }
                }
            case .unknownSegment where phase == .following && Self.distinctWords(heardWindow()) < 8:
                break   // too little real singing to judge (intro, filler)
            case .unknownSegment where phase == .following:
                // The singing doesn't match this song's lyrics. When song recognition named
                // it (its catalogue sometimes mislabels a recording), stop trusting that
                // name for a while, or it would keep switching back.
                if let song, !mashupMode, songLyrics.count <= 1 {
                    rejectedGroups[Self.songGroup(song)] = now
                    print("[Undersong] lyrics don't match the singing: not trusting \(song.title) for 5 min")
                }
                // Try to name the new part from its words before falling back.
                Task { await identifyByWords() }
                syncNote = songLyrics.count > 1 || medley.isMashup
                    ? "New part of the mashup: translating what it hears while UnderSong finds the song"
                    : "These lyrics don't match this version, so UnderSong is translating what it hears"
                beginTranscribing()
                return
            default:
                break
            }
        }

        if phase == .following { recordTiming(at: now) }
        if phase == .following, let follow = quranFollow {
            // A recited surah: the ayah being recited now, from the last place heard at the reciter's pace.
            // Other speech heard since the last ayah (a translation, before it's known to come
            // after every ayah): the reciter has stopped, so the card doesn't run on into the
            // next ayah while it's read. Before a second place is heard, only a clear pause
            // ends the ayah (see `RecitationFollow.predicted`): the words come in clips, and a
            // translation may be on its way.
            let held = !follow.waitsBetweenAyahs && otherSpeechAt.contains { $0 > follow.heardAt }
            let firstPlace = !follow.waitsBetweenAyahs && follow.paceSamples == 0
            // Moved on by the seconds the reciter's voice has been heard since, at their pace per
            // letter, and into the next ayah once the voice paused about where this one ends
            // and came back: not in the pauses between ayahs (Alafasy's next ayah showed up to
            // 3 s before he began it), not by a pace per word (al-Mulk's long 2nd and 5th
            // ayahs were left 4 and 10 s early), and not once the sound has stopped.
            var place: (ayah: Int, word: Int)
            if let voiced = singing.voicedSeconds(from: follow.heardAt, to: now) {
                // From a little before the place heard: its word's time is known to a second or so,
                // and the pause after an ayah's last word can come before it.
                var pauses = singing.voicePauses(from: follow.heardAt - 1.5, relativeTo: follow.heardAt)
                // Heard short of the ayah's end, in a clip that ended where the reciter paused
                // after it: that pause comes before the ayah's last words, not after them.
                // (Sudais's breath before al-Mulk 9's last word, "كبير", heard at "ضلال", was
                // taken for its end, and the 10th was shown 2.7 s early.)
                let breath = breathAfterPlace(follow, pauses: pauses)
                if let end = endAfterLastWord(follow, pauses: pauses, now: now) { pauses.append(end) }
                place = follow.predicted(voiced: voiced, pauses: pauses, holding: held, voiceOn: singing.voiceIsOn(at: now),
                                         firstPlace: firstPlace, breath: breath)
                #if DEBUG
                // Waiting at an ayah's end: why, once a second (the card left Minshawi's 5th
                // ayah 4.5 s late, and the log only showed the moment it moved).
                if SimulatedPlay.isOn, place.ayah == follow.ayah, place.word >= (follow.wordCounts[safe: follow.ayah - 1] ?? 1) - 1,
                   now - lastCardWaitLog >= 1 {
                    lastCardWaitLog = now
                    print(String(format: "[Undersong] quran card: waiting at the end of %d at %.1f s, from %d:%d, %.1f s of voice since, held %@, first place %@, voice %@, pauses at %@%@",
                                 follow.ayah, SimulatedPlay.elapsed, follow.ayah, follow.word, voiced, held ? "yes" : "no", firstPlace ? "yes" : "no",
                                 singing.voiceIsOn(at: now) ? "on" : "off",
                                 pauses.map { String(format: "%.1f (%.2f s long)", $0.at, $0.length) }.joined(separator: ", "),
                                 breath.map { String(format: ", a breath after the place at %.1f", $0.at) } ?? ""))
                }
                if SimulatedPlay.isOn, place.ayah > loggedCardAyah {
                    print(String(format: "[Undersong] quran card: from %d:%d, %.1f s of voice since, pace %.3f s a letter%@, end pause %.2f s, pauses at %@%@",
                                 follow.ayah, follow.word, voiced, follow.letterPace, follow.secondsPerLetter == nil ? " (usual)" : "", follow.endPause,
                                 pauses.map { String(format: "%.1f (%.2f s long)", $0.at, $0.length) }.joined(separator: ", "),
                                 breath.map { String(format: ", a breath after the place at %.1f", $0.at) } ?? ""))
                }
                #endif
            } else {
                place = follow.predicted(at: now, holding: held || firstPlace)
            }
            // Run on into the next ayah, then a translation began and the card waits at the
            // end of the one heard: it stays on the ayah it moved to rather than stepping back.
            // Only a place heard since (a repeat) takes it back: not a reply that comes late with
            // words said before the card moved on (al-Mulk's 8th ayah, placed again 3 s after
            // the sound ended, took the card back from the 9th).
            // But run on from the first place heard, before a translation after it was known
            // of: back to the ayah heard, whose translation is being read.
            if let floor = quranCardFloor, floor.surah == follow.surah, place.ayah < floor.ayah, !(firstPlace && held),
               floor.heardAt == follow.heardAt || follow.heardAt < floor.since {
                place = (floor.ayah, floor.word)
            }
            let since = quranCardFloor.flatMap { $0.surah == follow.surah && $0.ayah == place.ayah ? $0.since : nil } ?? now
            quranCardFloor = (follow.surah, place.ayah, place.word, follow.heardAt, since)
            if SimulatedPlay.isOn, place.ayah != loggedCardAyah {
                loggedCardAyah = place.ayah
                print(String(format: "[Undersong] quran card: ayah %d at %.1f s", place.ayah, SimulatedPlay.elapsed))
            }
            let progress = min(1, Double(place.word + 1) / Double(follow.wordCounts[safe: place.ayah - 1] ?? 1))
            let words = max(1, lyrics?.lines[safe: place.ayah - 1]?.words.count ?? 1)
            position = .init(lineIndex: place.ayah - 1, lineProgress: progress,
                             wordIndex: max(0, min(words - 1, Int(progress * Double(words) - 0.5))))
            currentBreak = nil
        } else if phase == .following {
            let lead = settings.slowMode ? 1.5 : 0
            // Published line times usually mark the very start of the first syllable (or a
            // little before it): show each line a moment later so it lands on the singing.
            // Stopped: hold the line that was showing when it paused; nothing after the end.
            position = playbackStop == .ended ? nil : medley.position(atClock: (heldAt ?? now) + lead + syncNudge - Self.displayDelay)
            // A mapped video in the app's own player: straight from the map, beats included.
            var mapped = false
            if let map = embeddedMap, let shown = lyrics, shown.recordID == map.recordID, let video = embeddedVideoTime {
                position = map.position(in: shown, atVideo: video + lead + syncNudge - Self.displayDelay)
                mapped = true
            } else if let placed = placedListenMap, let video = placed.aligner.videoTime(atClock: heldAt ?? now) {
                // The video in the YouTube app, placed by what's heard: its map, beats and jumps included.
                position = placed.aligner.map.position(in: placed.lyrics, atVideo: video + lead + syncNudge - Self.displayDelay)
                mapped = true
            }
            // A remix's own beat: "(music playing)" with the line that comes next, not a line nobody sings.
            // A map knows the remix's beats: the guesses below are for unmapped videos.
            if !mapped, remixVoiceBreakAt != nil, let p = position, !p.isBreak {
                let next = lyrics.map { p.lineIndex + 1 < $0.lines.count ? p.lineIndex + 1 : p.lineIndex } ?? p.lineIndex
                position = .init(lineIndex: p.lineIndex, lineProgress: 1, wordIndex: 0, isBreak: true, upcomingLineIndex: next, upcomingIn: nil)
            }
            // "(music playing)" only when nobody is singing: a voice heard means the timing
            // is a little off, so show the line coming up (or keep the last one) instead.
            if !mapped, let p = position, p.isBreak, playbackStop == nil, let shown = lyrics, voiceHeardRecently(at: now) {
                let lines = shown.lines
                let hasWords: (Int) -> Bool = { lines.indices.contains($0) && !lines[$0].text.trimmingCharacters(in: .whitespaces).isEmpty }
                let intro = (lines.first?.start ?? 0) > (medley.activeTracker?.lyricTime(atClock: now) ?? 0)
                if let next = p.upcomingLineIndex, hasWords(next), (p.upcomingIn ?? .infinity) < (intro ? 10 : 6) {
                    position = .init(lineIndex: next, lineProgress: 0, wordIndex: 0)
                } else if !intro, hasWords(p.lineIndex) {
                    position = .init(lineIndex: p.lineIndex, lineProgress: 1, wordIndex: max(0, lines[p.lineIndex].words.count - 1))
                }
                if position?.isBreak == false, now - lastVoiceBreakLog > 20 {
                    lastVoiceBreakLog = now
                    print("[Undersong] a voice is heard where the lyrics have a break: showing line \(position?.lineIndex ?? -1) instead")
                }
            }
            // Exact map in the app's own player: shown as it is. Otherwise held steady, so a
            // beat can't flip the card between lines (or a line and a break) many times a second.
            if (embeddedMap == nil || embeddedVideo == nil) && placedListenMap == nil { position = steady(position, at: now) } else { steadyShown = position; steadyPending = nil }
            if let p = position, p.isBreak {
                if currentBreak == nil || currentBreak?.next != p.upcomingLineIndex {
                    currentBreak = (p.upcomingLineIndex, max(1, p.upcomingIn ?? 6))
                }
            } else {
                currentBreak = nil
            }
        }

        if isMusicBreak, lastLineIndex != -1 {
            lastLineIndex = -1
            liveActivity.showBreak(next: nextLine, listening: true)
        } else if let line = currentLine, position?.lineIndex != lastLineIndex {
            lastLineIndex = position?.lineIndex
            #if DEBUG
            // What's on the card, to check spelling and translation (development only).
            print("[Undersong] shown\(SimulatedPlay.isOn ? String(format: " at %.1f s", SimulatedPlay.elapsed) : ""): \(line.text.prefix(40)) | \(line.transliteration?.prefix(40) ?? "-") | \(line.translation?.prefix(40) ?? "-")")
            #endif
            liveActivity.update(line: line, script: script, listening: true)
            SharedStore.defaults.set(line.text, forKey: SharedStore.Key.lastLine)
            SharedStore.defaults.set(line.translation, forKey: SharedStore.Key.lastTranslation)
        }
        pip.render(session: self, settings: settings)

        // A song counts toward the free tier only after 30 s on screen.
        if let key = pendingCountKey, let since = shownSince, usage.policy.shouldCount(shownFor: now - since) {
            usage.record(songKey: key, isPro: subscriptions.entitlement.isPro)
            pendingCountKey = nil
        }

        // Never keep listening when nothing is playing (the mic is silent during a call, so skip then).
        // The app's own player has no sound to hear: its own state says whether it plays.
        if hearing, embeddedVideo == nil, level < 0.02 {
            if quietSince == nil { quietSince = now }
            // With the floating window or screen reading on, the user is clearly in the
            // middle of something (choosing the next video, an ad): wait much longer. A
            // conversation can go quiet for a while (a meal, a long think): longer still.
            let limit: TimeInterval = isCaptions ? 600 : pip.isActive || isScreenReading ? 300 : 90
            if let q = quietSince, now - q > limit {
                syncNote = isCaptions ? "Stopped listening: no one spoke for \(Int(limit / 60)) minutes"
                    : "Stopped listening: no music for \(Int(limit / 60)) minute\(limit >= 120 ? "s" : "")"
                print("[Undersong] auto-stop after \(Int(limit)) s of silence")
                stop(keepPiP: true)
            }
        } else {
            quietSince = nil
        }
    }

    // MARK: - Helpers

    /// Recently heard words, spelled in the lyrics' script so they can be compared. Urdu
    /// songs are heard with the Hindi speech model, so its Devanagari becomes Urdu letters.
    private func heardWindow() -> [HeardWord] {
        let cutoff = SessionClock.now - 10
        let words = (transcriber.window(seconds: 10) + screenWords.filter { $0.time >= cutoff } + cloudWords.filter { $0.time >= cutoff })
            .sorted { $0.time < $1.time }
        return inLyricsScript(words)
    }

    /// Heard words written in the lyrics' own script (Whisper writes Hindi in Devanagari,
    /// a copy may be in Urdu letters or Roman), so they can be lined up with the lyrics.
    private func inLyricsScript(_ words: [HeardWord]) -> [HeardWord] {
        let target = originalScript
        guard let first = words.first(where: { !$0.text.isEmpty }) else { return words }
        let heardScript = Script.detect(in: first.text)
        let display: DisplayScript? = switch target {
        case .nastaliq: .urdu
        case .devanagari: .devanagari
        case .gurmukhi: .gurmukhi
        case .latin where lyrics?.language?.isHindustani == true: .roman
        default: nil
        }
        guard heardScript != target, let display else { return words }
        return words.map {
            HeardWord(text: ScriptConverter.convert($0.text, from: heardScript, language: .hindi, to: display).text, time: $0.time)
        }
    }

    private func reset() {
        captionsFinishUntil = 0
        // A restart (the floating window's ▶) should pick the title on screen up again at once.
        triedScreenTitles = []
        timedCopyTried = []
        lastVoiceWordAt = -1000
        remixVoiceBreakAt = nil
        remixHeldFrom = nil
        mashupMode = false
        micPreferred = false
        micTrialUntil = 0
        playerOffset = nil
        playerOffsetSong = nil
        playbackStop = nil
        heldAt = nil
        ended = nil
        videoTitle = nil
        captionsChosenFor = nil
        captionTimes = []
        songCaptions = []
        translatedCaptionsSong = nil
        loggedRemixClock = false
        lastPlayerTimeReading = nil
        videoClockUnreliable = nil
        clockDisagreement = nil
        heardSpeed = nil
        lastQuickBarAt = 0
        playerDuration = nil
        videoLengthLookups = []
        captionedVideo = nil
        captionsSeen = nil
        versionLyricsFor = nil
        if wantsCaptionCrops {
            wantsCaptionCrops = false
            SharedStore.defaults.set(false, forKey: "wantsCaptionCrops")
        }
        captionChecks = []
        lastBar = nil
        barAdvancedAt = nil
        lastMatchAt = 0
        appAudio.isYielding = false
        cloudWords = []
        lastCaptionLine = nil
        lastCaptionWordAt = nil
        unshownHeard = []
        religiousTalk = false
        spokenLanguage = nil
        heardLanguages = []
        languageSettled = false
        openingHeardAt = nil
        nextOpeningHeardAt = nil
        livePreview = nil
        livePreviewTranslation = nil
        livePreviewExtends = false
        previewMeaning = nil
        previewTranslatingSince = nil
        refinedLineTexts = [:]
        translationShown = [:]
        quotedAyahs = []
        quotedLines = [:]
        quoteRun = (0, 0)
        quranFollow = nil
        quranHeard = []
        captionsBeforeQuran = nil
        quranMissSince = nil
        quranLeft = nil
        reciterLeft = nil
        quranInterludes = []
        recitedWords = []
        arabicHeard = []
        quranWordsHeardAt = nil
        basmalaHeard = nil
        arabicSungAt = []
        sungInArabic = false
        quranCardFloor = nil
        otherSpeechAt = []
        ayahsStraightOn = 0
        recitedAt = nil
        singing.recitationNearby = false
        Theme.quranFont = nil
        candidateLyrics = [:]
        pendingVerification = nil
        verifiedGroups = []
        unbackedGroups = []
        songStartedKeyForScore = nil
        scoredKeys = []
        timingKey = nil
        stickers = []
        captionSpans = [:]
        loggedOwnCaptions = []
        wordsNamed = nil
        remixReturnKey = nil
        pendingCaption = nil
        shownCaptions = []
        lastFlushedCaption = nil
        playerCaptionLines = []
        playerCaptionTimes = []
        lastPlayerCaptionVideoTime = nil
        earlyPlayerCaptions = []
        captionTextForLanguage = ""
        lastCaptionLanguageCheck = -.infinity
        lastPlayerCaptionAt = -.infinity
        stripLines = []
        stripCaptionTimes = []
        captionGrewAt = -.infinity
        lastStripCaptionAt = -.infinity
        if wantsCaptionStrip {
            wantsCaptionStrip = false
            SharedStore.defaults.set(false, forKey: SharedStore.Key.wantsCaptionStrip)
        }
        timelines = [:]
        pastedTimeline = nil
        mashupOffsets = [:]
        activeTimelineKey = nil
        timelineIndex = nil
        timelineSongs = [:]
        timelineMisses = []
        timelineLookups = []
        recognizer.shortWindows = false
        mashupName = nil
        recentMatches = []
        tentativeSong = nil
        song = nil
        artworkURL = nil
        lyrics = nil
        position = nil
        steadyShown = nil
        steadyPending = nil
        placementUnsure = false
        pendingJump = nil
        listenAligner = nil
        lastWordsNotedAt = -.infinity
        listenMapTitle = nil
        medley = MedleyTracker()
        songLyrics = [:]
        songIdentities = [:]
        songStartedAt = nil
        micPause = nil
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

    /// A saved song by its title alone (recognition saves under the recording's ISRC, the
    /// screen title only has the name): the most recently played one with that name.
    private func savedSong(titled title: String) -> SavedSong? {
        guard let modelContext else { return nil }
        let wanted = TextNormalizer.normalize(LRCLIBClient.cleanTitle(title))
        guard wanted.count >= 3, let all = try? modelContext.fetch(FetchDescriptor<SavedSong>(sortBy: [SortDescriptor(\.lastPlayed, order: .reverse)])) else { return nil }
        return all.first { TextNormalizer.normalize(LRCLIBClient.cleanTitle($0.title)) == wanted }
    }

    private func savedSong(for identity: SongIdentity) -> SavedSong? {
        guard let modelContext else { return nil }
        let key = identity.stableKey
        return try? modelContext.fetch(FetchDescriptor<SavedSong>(predicate: #Predicate { $0.key == key })).first
    }

    private func save(_ lyrics: Lyrics, for identity: SongIdentity) {
        guard let modelContext, !identity.title.isEmpty else { return }
        var identity = identity
        // Each time captions run is its own transcript, even of the same video.
        if isCaptions, identity.artist == "Live captions", let started = captionsStartedAt {
            identity.isrc = "captions-\(Int(started.timeIntervalSince1970))"
        }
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

    /// A saved copy's lyrics, without its translations when they're in another language than
    /// the one chosen now: they're translated again as the song shows.
    private func savedLyrics(_ saved: SavedSong) -> Lyrics? {
        guard let lyrics = saved.lyrics else { return nil }
        return saved.targetLanguageCode == settings.targetLanguage.rawValue ? lyrics : Self.withoutTranslations(lyrics)
    }

    static func withoutTranslations(_ lyrics: Lyrics) -> Lyrics {
        var lyrics = lyrics
        for i in lyrics.lines.indices {
            lyrics.lines[i].translation = nil
            lyrics.lines[i].note = nil
        }
        return lyrics
    }

    /// A saved song only counts as translated if its lines actually carry translations
    /// (an earlier failed attempt still saved the song).
    static func isTranslated(_ lyrics: Lyrics, saved: SavedSong, target: SongLanguage) -> Bool {
        saved.targetLanguageCode == target.rawValue
            && lyrics.lines.contains { !$0.text.isEmpty }
            && lyrics.lines.filter { !$0.text.isEmpty }.allSatisfy { $0.translation?.isEmpty == false }
    }

    static func language(for lyrics: Lyrics, preferring preferred: [SongLanguage]) -> SongLanguage {
        // Bollywood lyrics online are often in English letters ("tere bina jiya jaye na").
        if lyrics.script == .latin {
            let texts = lyrics.lines.map(\.text)
            // For someone who listens to Hindi/Urdu songs, a smaller share of known
            // Hindustani words is enough: English songs have almost none.
            let listensToHindustani = preferred.contains(where: \.isHindustani)
            if SongLanguage.looksLikeRomanHindustani(texts)
                || listensToHindustani && SongLanguage.romanHindustaniShare(texts) >= 0.1 {
                return preferred.first(where: \.isHindustani) ?? .hindi
            }
            // Which language in English letters: by the words (Shape of You was taken for
            // Spanish, the first language written in them, and translated "es → ur").
            let recognizer = NLLanguageRecognizer()
            let latin = SongLanguage.allCases.filter { $0.script == .latin }
            recognizer.languageConstraints = latin.map { NLLanguage(rawValue: $0.rawValue) }
            recognizer.processString(texts.prefix(40).joined(separator: "\n"))
            if let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.6,
               let found = SongLanguage(rawValue: String(best.key.rawValue.prefix(while: { $0 != "-" }))), found.script == .latin {
                return found
            }
        }
        return language(for: lyrics.script, preferring: preferred)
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
        case .cyrillic: return .russian
        case .han: return .chinese
        case .japanese: return .japanese
        case .latin: return .spanish
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
