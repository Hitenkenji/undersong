import SwiftUI
import UndersongCore

/// The language the lyrics (or captions) are translated into, switched right where they're
/// read while they play: the lines being sung change to it within a moment, the rest after.
struct TranslationLanguageMenu: View {
    @Environment(UserSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Picker("Translate into", selection: $settings.targetLanguage) {
                ForEach(SongLanguage.allCases) { Text($0.displayName).tag($0) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe").imageScale(.small)
                Text(settings.targetLanguage.displayName)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .contentShape(Capsule())
        }
        .foregroundStyle(Theme.ink)
        .accessibilityLabel("Translate into \(settings.targetLanguage.displayName)")
        .accessibilityHint("Changes the translation language while it plays")
    }
}
