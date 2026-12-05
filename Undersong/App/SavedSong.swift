import Foundation
import SwiftData
import UndersongCore

/// A song in the user's history. Lyrics and translations are cached on this device only,
/// per the free lyrics strategy: our servers never hold lyric text.
@Model
final class SavedSong {
    @Attribute(.unique) var key: String
    var title: String
    var artist: String
    var lyricsData: Data
    var targetLanguageCode: String
    var firstPlayed: Date
    var lastPlayed: Date
    var playCount: Int
    var isFavorite: Bool

    init(identity: SongIdentity, lyrics: Lyrics, target: SongLanguage, now: Date = .now) {
        key = identity.stableKey
        title = identity.title
        artist = identity.artist
        lyricsData = (try? JSONEncoder().encode(lyrics)) ?? Data()
        targetLanguageCode = target.rawValue
        firstPlayed = now
        lastPlayed = now
        playCount = 1
        isFavorite = false
    }

    var lyrics: Lyrics? {
        get { try? JSONDecoder().decode(Lyrics.self, from: lyricsData) }
        set { if let newValue, let data = try? JSONEncoder().encode(newValue) { lyricsData = data } }
    }

    var identity: SongIdentity { SongIdentity(title: title, artist: artist) }
}
