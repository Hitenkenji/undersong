import AppIntents

/// "Start Undersong": opens the app and starts listening. Used by the Control Center /
/// Lock Screen button, Shortcuts, Siri and Back Tap (Settings › Accessibility › Touch).
struct StartListeningIntent: AppIntent {
    static let title: LocalizedStringResource = "Start UnderSong"
    static let description = IntentDescription("Open UnderSong and start listening for the song that's playing.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        SharedStore.defaults.set(Date().timeIntervalSince1970, forKey: SharedStore.Key.startListeningAt)
        return .result()
    }
}
