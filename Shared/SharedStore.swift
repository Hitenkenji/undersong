import Foundation

/// Small bits of state shared between the app and its extensions through the App Group.
enum SharedStore {
    static let appGroup = "group.com.undersong.shared"
    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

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
        /// Quick progress-bar readings, several a second (see the broadcast extension).
        static let screenBar = "screenBar"
        /// Set by "Start Undersong" (Control Center, Shortcuts, Back Tap).
        static let startListeningAt = "startListeningAt"
    }

    /// Hands a title to the app, which looks up its lyrics (see `LyricsSession.checkTitleHint`).
    static func postTitleHint(_ title: String, url: URL? = nil) {
        defaults.set(title, forKey: Key.titleHint)
        defaults.set(url?.absoluteString, forKey: Key.titleHintURL)
        defaults.set(Date().timeIntervalSince1970, forKey: Key.titleHintAt)
    }

    static var isPro: Bool {
        get { defaults.bool(forKey: Key.isPro) }
        set { defaults.set(newValue, forKey: Key.isPro) }
    }
}
