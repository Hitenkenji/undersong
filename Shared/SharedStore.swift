import Foundation

/// Small bits of state shared between the app and its extensions through the App Group.
enum SharedStore {
    #if CAPICHE
    static let appGroup = "group.com.capiche.shared"
    #else
    static let appGroup = "group.com.undersong.shared"
    #endif
    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    /// Whether this build may look up community lyrics (LRCLIB, lyrics.ovh): test builds only
    /// (UNDERSONG_COMMUNITY_LYRICS in project.yml). They aren't licensed, so App Store builds
    /// take a song's words from the video's own captions and from the singing instead.
    static let communityLyricsAllowed = (Bundle.main.object(forInfoDictionaryKey: "UndersongCommunityLyrics") as? String) == "1"

    /// The listener's community lyrics switch, where the build allows them (on by default).
    static var communityLyricsOn: Bool {
        communityLyricsAllowed && (defaults.object(forKey: Key.communityLyrics) as? Bool ?? true)
    }

    /// A random id made once on this phone, never tied to the listener: lets the server tell
    /// two phones' submissions apart (two timings agreeing must come from two phones).
    static var installID: String {
        if let id = defaults.string(forKey: "installID") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "installID")
        return id
    }

    enum Key {
        static let isPro = "isPro"
        static let targetLanguage = "targetLanguage"
        static let romanizationStyle = "romanizationStyle"
        static let communityLyrics = "communityLyrics"
        static let lastSongTitle = "lastSongTitle"
        static let lastSongArtist = "lastSongArtist"
        static let lastLine = "lastLine"
        static let lastTranslation = "lastTranslation"
        /// A song or video title handed over by Share to Undersong, Safari or screen reading.
        static let titleHint = "titleHint"
        static let titleHintAt = "titleHintAt"
        /// The shared link the title came from, if any (mashup song lists come from it).
        static let titleHintURL = "titleHintURL"
        /// Screen reading (broadcast extension): whether it's on, and the latest text seen.
        static let screenReading = "screenReading"
        static let screenText = "screenText"
        /// When the broadcast extension last received anything from iOS. iOS can end the
        /// extension without telling it (installing a new build does), leaving
        /// `screenReading` set: the app trusts the flag only while this is recent.
        static let screenReadingBeat = "screenReadingBeat"
        /// Quick progress-bar readings, several a second (see the broadcast extension).
        static let screenBar = "screenBar"
        /// Quick readings of the video's caption strip alone, several a second while captions
        /// show and the app asks for them (`wantsCaptionStrip`), so each caption reaches the
        /// app as it appears.
        static let screenCaptions = "screenCaptions"
        static let wantsCaptionStrip = "wantsCaptionStrip"
        /// Set by "Start Undersong" (Control Center, Shortcuts, Back Tap).
        static let startListeningAt = "startListeningAt"
    }

    /// Hands a title to the app, which looks up its lyrics (see `LyricsSession.checkTitleHint`).
    static func postTitleHint(_ title: String, url: URL? = nil) {
        defaults.set(title, forKey: Key.titleHint)
        defaults.set(url?.absoluteString, forKey: Key.titleHintURL)
        defaults.set(Date().timeIntervalSince1970, forKey: Key.titleHintAt)
    }

    /// Seconds without word from the extension before screen reading counts as stopped.
    static let screenReadingStaleAfter: TimeInterval = 30

    /// Whether screen reading is really running: switched on, and heard from lately.
    static var screenReadingAlive: Bool {
        guard defaults.bool(forKey: Key.screenReading) else { return false }
        let beat = defaults.double(forKey: Key.screenReadingBeat)
        return beat > 0 && Date().timeIntervalSince1970 - beat < screenReadingStaleAfter
    }

    static var isPro: Bool {
        get { defaults.bool(forKey: Key.isPro) }
        set { defaults.set(newValue, forKey: Key.isPro) }
    }
}
