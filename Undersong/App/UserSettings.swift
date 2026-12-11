import Foundation
import Observation
import UndersongCore

/// User preferences, persisted to the shared App Group so the Safari extension and
/// widgets see the same choices.
@Observable
final class UserSettings {
    private let store = SharedStore.defaults

    var hasOnboarded: Bool { didSet { store.set(hasOnboarded, forKey: "hasOnboarded") } }
    /// Languages the user mostly listens to, in priority order (first is tried first by speech).
    var listeningLanguages: [SongLanguage] { didSet { store.set(listeningLanguages.map(\.rawValue), forKey: "listeningLanguages") } }
    var targetLanguage: SongLanguage { didSet { store.set(targetLanguage.rawValue, forKey: SharedStore.Key.targetLanguage) } }
    var romanizationStyle: RomanizationStyle { didSet { store.set(romanizationStyle.rawValue, forKey: SharedStore.Key.romanizationStyle) } }
    var showOriginal: Bool { didSet { store.set(showOriginal, forKey: "showOriginal") } }
    var showTranslation: Bool { didSet { store.set(showTranslation, forKey: "showTranslation") } }
    var showKaraoke: Bool { didSet { store.set(showKaraoke, forKey: "showKaraoke") } }
    /// The listener's switch for community lyrics (synced lyrics from LRCLIB, fetched on this
    /// device). Only test builds have them (see `SharedStore.communityLyricsAllowed`).
    var communityLyricsChoice: Bool { didSet { store.set(communityLyricsChoice, forKey: SharedStore.Key.communityLyrics) } }
    /// Whether community lyrics are looked up: the listener's choice, where the build allows them.
    var useCommunityLyrics: Bool {
        get { SharedStore.communityLyricsAllowed && communityLyricsChoice }
        set { communityLyricsChoice = newValue }
    }
    /// Send short clips to Undersong's backend so Whisper can hear the sung words
    /// (mashups, unknown songs). Off by default: otherwise audio never leaves the phone.
    var recogniseSingingOnline: Bool { didSet { store.set(recogniseSingingOnline, forKey: "recogniseSingingOnline") } }
    var cardStyle: CardStyle { didSet { store.set(cardStyle.rawValue, forKey: "cardStyle") } }
    var textScale: Double { didSet { store.set(textScale, forKey: "textScale") } }
    var slowMode: Bool { didSet { store.set(slowMode, forKey: "slowMode") } }
    var liveActivityEnabled: Bool { didSet { store.set(liveActivityEnabled, forKey: "liveActivityEnabled") } }
    /// Floating window shape: the full card, or a thin strip with just the current line.
    var pipLayout: PiPLayout { didSet { store.set(pipLayout.rawValue, forKey: "pipLayout") } }
    /// 0 = plain black behind the words (least in the way), 1 = the full card look.
    var pipBackground: Double { didSet { store.set(pipBackground, forKey: "pipBackground") } }
    var pipTextScale: Double { didSet { store.set(pipTextScale, forKey: "pipTextScale") } }
    /// The floating window's background colour (`look` follows the card look).
    var pipColor: PiPColor { didSet { store.set(pipColor.rawValue, forKey: "pipColor") } }
    /// Share which song and lyrics copy worked for a video, and its timing (never lyric
    /// text or audio), and use what other listeners confirmed for the same video or song.
    var shareWhatWorks: Bool { didSet { store.set(shareWhatWorks, forKey: "shareWhatWorks") } }
    /// The listener said not to remind them to turn on a video's captions.
    var captionsTipOff: Bool { didSet { store.set(captionsTipOff, forKey: "captionsTipOff") } }
    /// Have caption strips read online (Google's text reader) when the iPhone can't read
    /// their script, such as Hindi in Devanagari.
    var readCaptionsOnline: Bool { didSet { store.set(readCaptionsOnline, forKey: "readCaptionsOnline") } }
    /// Listen also opens iOS's Start Broadcast sheet (screen reading), when it isn't on yet.
    var startScreenReadingWithListen: Bool { didSet { store.set(startScreenReadingWithListen, forKey: "startScreenReadingWithListen") } }
    /// What Listen does: follow songs and their lyrics, or caption anything (talks,
    /// lectures, videos) as it's said, with translation.
    var listenMode: ListenMode { didSet { store.set(listenMode.rawValue, forKey: "listenMode") } }
    /// How a recited surah's Arabic is written (Uthmani or IndoPak, and the font).
    var quranFont: QuranFont { didSet { store.set(quranFont.rawValue, forKey: "quranFont") } }
    /// Script to show each song language in, e.g. "hi" → "urdu" shows Hindi songs in Urdu letters.
    var displayScripts: [String: String] { didSet { store.set(displayScripts, forKey: "displayScripts") } }

    func displayScript(for language: SongLanguage?) -> DisplayScript {
        guard let language else { return .original }
        return displayScripts[language.rawValue].flatMap(DisplayScript.init(rawValue:)) ?? .original
    }

    /// Per-song timing nudge in seconds (positive shows lines earlier), keyed by song key.
    var syncNudges: [String: Double] { didSet { store.set(syncNudges, forKey: "syncNudges") } }
    func syncNudge(for songKey: String) -> Double { syncNudges[songKey] ?? 0 }
    func setSyncNudge(_ value: Double, for songKey: String) { syncNudges[songKey] = value == 0 ? nil : value }

    /// Whether the listener picked a script for this language's songs.
    func hasChosenDisplayScript(for language: SongLanguage?) -> Bool {
        language.map { displayScripts[$0.rawValue] != nil } ?? false
    }

    func setDisplayScript(_ script: DisplayScript, for language: SongLanguage?) {
        guard let language else { return }
        displayScripts[language.rawValue] = script.rawValue
    }

    init() {
        let d = SharedStore.defaults
        hasOnboarded = d.bool(forKey: "hasOnboarded")
        let saved = (d.stringArray(forKey: "listeningLanguages") ?? []).compactMap(SongLanguage.init(rawValue:))
        listeningLanguages = saved.isEmpty ? [.urdu, .hindi] : saved
        targetLanguage = d.string(forKey: SharedStore.Key.targetLanguage).flatMap(SongLanguage.init(rawValue:))
            ?? SongLanguage(rawValue: Locale.current.language.languageCode?.identifier ?? "en") ?? .english
        romanizationStyle = d.string(forKey: SharedStore.Key.romanizationStyle).flatMap(RomanizationStyle.init(rawValue:)) ?? .casual
        showOriginal = d.object(forKey: "showOriginal") as? Bool ?? true
        showTranslation = d.object(forKey: "showTranslation") as? Bool ?? true
        showKaraoke = d.object(forKey: "showKaraoke") as? Bool ?? true
        communityLyricsChoice = d.object(forKey: SharedStore.Key.communityLyrics) as? Bool ?? true
        recogniseSingingOnline = d.bool(forKey: "recogniseSingingOnline")
        cardStyle = d.string(forKey: "cardStyle").flatMap(CardStyle.init(rawValue:)) ?? .glass
        textScale = d.object(forKey: "textScale") as? Double ?? 1
        slowMode = d.bool(forKey: "slowMode")
        liveActivityEnabled = d.object(forKey: "liveActivityEnabled") as? Bool ?? true
        pipLayout = d.string(forKey: "pipLayout").flatMap(PiPLayout.init(rawValue:)) ?? .card
        pipBackground = d.object(forKey: "pipBackground") as? Double ?? 1
        pipTextScale = d.object(forKey: "pipTextScale") as? Double ?? 1
        pipColor = d.string(forKey: "pipColor").flatMap(PiPColor.init(rawValue:)) ?? .look
        shareWhatWorks = d.object(forKey: "shareWhatWorks") as? Bool ?? true
        captionsTipOff = d.bool(forKey: "captionsTipOff")
        readCaptionsOnline = d.object(forKey: "readCaptionsOnline") as? Bool ?? true
        startScreenReadingWithListen = d.object(forKey: "startScreenReadingWithListen") as? Bool ?? true
        displayScripts = d.dictionary(forKey: "displayScripts") as? [String: String] ?? [:]
        listenMode = d.string(forKey: "listenMode").flatMap(ListenMode.init(rawValue:)) ?? .songs
        quranFont = d.string(forKey: "quranFont").flatMap(QuranFont.init(rawValue:)) ?? .kfgqpcHafs
        syncNudges = d.dictionary(forKey: "syncNudges") as? [String: Double] ?? [:]
    }
}

enum ListenMode: String, CaseIterable, Identifiable {
    case songs, captions
    var id: String { rawValue }
    var title: String { self == .songs ? "Songs" : "Captions" }
}

enum PiPLayout: String, CaseIterable, Identifiable {
    case card, strip
    var id: String { rawValue }
    var title: String { self == .card ? "Card" : "Compact strip" }
}
