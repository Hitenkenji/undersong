import Foundation

/// The app's name in messages people see: the shared code builds both UnderSong (songs)
/// and Capiche (captions and translation for anything said).
enum AppBrand {
    #if CAPICHE
    static let name = "Capiche"
    /// Its screen broadcast extension, for the system's Screen Broadcast sheet.
    static let broadcastExtension = "com.capiche.app.broadcast"
    #else
    static let name = "UnderSong"
    static let broadcastExtension = "com.undersong.app.broadcast"
    #endif
}
