import Foundation

/// The app's name in messages people see: the shared code builds both UnderSong (songs)
/// and Capiche (captions and translation for anything said).
enum AppBrand {
    #if CAPICHE
    static let name = "Capiche"
    #else
    static let name = "UnderSong"
    #endif
}
