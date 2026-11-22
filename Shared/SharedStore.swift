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
    }

    static var isPro: Bool {
        get { defaults.bool(forKey: Key.isPro) }
        set { defaults.set(newValue, forKey: Key.isPro) }
    }
}
