import Foundation
import UIKit

/// The app's name in messages people see: the shared code builds both UnderSong (songs)
/// and Capiche Live (captions and translation for anything said).
enum AppBrand {
    #if CAPICHE
    static let name = "Capiche Live"
    /// Its screen broadcast extension, for the system's Screen Broadcast sheet.
    static let broadcastExtension = "com.capiche.app.broadcast"
    #else
    static let name = "UnderSong"
    static let broadcastExtension = "com.undersong.app.broadcast"
    #endif
}

/// "iPhone" or "iPad", for messages that name the device ("hears your iPad's own sound").
@MainActor
enum Device {
    static var name: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
}

/// The apps' public pages: privacy, terms and support. On GitHub until the apps' own domain
/// serves them (capichelive.app).
enum AppLinks {
    private static let docs = "https://github.com/Hitenkenji/undersong/blob/main/docs/"
    static let privacy = URL(string: docs + "privacy.md")!
    static let terms = URL(string: docs + "terms.md")!
    static let support = URL(string: docs + "support.md")!
    /// Apple's standard licence agreement for apps, which the terms build on.
    static let appleEULA = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
}

/// What online hearing ("Recognise singing online", Capiche Live's "Sharper captions") sends
/// and to whom, said wherever it's turned on.
enum OnlineHearing {
    #if CAPICHE
    static let disclosure = "Short clips go to Capiche Live's server, where ElevenLabs or Cloudflare writes out what's said (Google Gemini a Quran recitation). Capiche Live doesn't keep them."
    #else
    static let disclosure = "Short clips of the music go to UnderSong's server, where Google Gemini or Cloudflare's Whisper writes down the sung words. UnderSong doesn't keep them, but Google may keep clips to improve its services."
    #endif
}
