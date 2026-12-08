import ActivityKit
import Foundation

/// Live Activity shown on the Lock Screen and in the Dynamic Island while a song plays.
/// Line-level only: ActivityKit throttles updates, so word-level karaoke stays in the app/PiP.
struct LyricsActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var line: String
        var translation: String?
        var transliteration: String?
        var isRightToLeft: Bool
        var isListening: Bool
    }

    var songTitle: String
    var artist: String
}
