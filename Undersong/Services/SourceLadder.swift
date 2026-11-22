import Foundation

/// Where the lyrics on screen came from, most accurate first. The app always takes the
/// highest step it can get, and shows which one in a small label.
enum LyricsSourceKind: Int, CaseIterable, Comparable {
    case synced, plain, transcript, captions, heard

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .synced: "Published lyrics, timed"
        case .plain: "Published lyrics, timed by Undersong"
        case .transcript: "YouTube transcript"
        case .captions: "Captions on screen"
        case .heard: "What the mic hears"
        }
    }

    var short: String {
        switch self {
        case .synced: "Synced"
        case .plain: "Lyrics"
        case .transcript: "Transcript"
        case .captions: "CC"
        case .heard: "Mic"
        }
    }
}

/// Translation engines, best first.
enum TranslationEngine: Int, CaseIterable, Comparable {
    case claude, freeAI, appleIntelligence, youtubeCaptions, appleTranslate

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .claude: "Claude"
        case .freeAI: "Free online AI"
        case .appleIntelligence: "Apple Intelligence"
        case .youtubeCaptions: "YouTube English captions"
        case .appleTranslate: "Apple Translate"
        }
    }

    var short: String {
        switch self {
        case .claude: "Claude"
        case .freeAI: "AI"
        case .appleIntelligence: "Apple AI"
        case .youtubeCaptions: "YT"
        case .appleTranslate: "Apple"
        }
    }
}
