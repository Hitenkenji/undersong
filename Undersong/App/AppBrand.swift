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
