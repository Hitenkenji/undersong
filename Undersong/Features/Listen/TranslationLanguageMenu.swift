import SwiftUI
import UndersongCore

/// The language the lyrics (or captions) are translated into, switched right where they're
/// read while they play: the lines being sung change to it within a moment, the rest after.
struct TranslationLanguageMenu: View {
    @Environment(UserSettings.self) private var settings
    /// Smaller, for a card's header row.
    var compact = false

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Picker("Translate into", selection: $settings.targetLanguage) {
                ForEach(SongLanguage.allCases) { Text($0.displayName).tag($0) }
            }
        } label: {
            HStack(spacing: compact ? 4 : 5) {
                Image(systemName: "globe").imageScale(.small)
                Text(settings.targetLanguage.displayName).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
            .padding(.horizontal, compact ? 9 : 12)
            .padding(.vertical, compact ? 6 : 7)
            .fixedSize()
            .background(.ultraThinMaterial, in: Capsule())
            .contentShape(Capsule())
        }
        .foregroundStyle(Theme.ink)
        .accessibilityLabel("Translate into \(settings.targetLanguage.displayName)")
        .accessibilityHint("Changes the translation language while it plays")
    }
}
