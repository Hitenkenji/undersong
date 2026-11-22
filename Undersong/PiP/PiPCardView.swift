import SwiftUI
import UndersongCore

/// What the floating PiP window shows: current line large, translation under it,
/// karaoke spelling, and the next line faded.
struct PiPCardView: View {
    let title: String
    let current: LyricLine?
    let next: LyricLine?
    let position: LyricsTracker.Position?
    let script: Script
    let phase: LyricsSession.Phase
    let settings: UserSettings

    var body: some View {
        ZStack {
            background
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Text(title).font(.system(size: 11, weight: .semibold, design: .rounded)).lineLimit(1)
                        .foregroundStyle(settings.cardStyle.secondaryColor)
                    Spacer()
                    if current?.source == .audio {
                        Text("from audio").font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.white.opacity(0.12), in: Capsule())
                            .foregroundStyle(settings.cardStyle.secondaryColor)
                    }
                }
                Spacer(minLength: 0)
                if let current {
                    if settings.showOriginal {
                        KaraokeText(line: current, wordIndex: position?.wordIndex ?? -1, script: script,
                                    size: 20, baseColor: settings.cardStyle.textColor.opacity(0.55))
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                    }
                    if settings.showKaraoke, let t = current.transliteration, t != current.text {
                        Text(t).font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.saffron.opacity(0.95)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    if settings.showTranslation, let tr = current.translation {
                        Text(tr).font(.system(size: 14, weight: .regular, design: .rounded))
                            .foregroundStyle(settings.cardStyle.textColor.opacity(0.9))
                            .lineLimit(2).minimumScaleFactor(0.7)
                    }
                } else {
                    Text(placeholder).font(.system(size: 16, weight: .medium, design: .rounded))
                        .foregroundStyle(settings.cardStyle.secondaryColor)
                }
                Spacer(minLength: 0)
                if let next, !next.text.isEmpty {
                    Text(next.text).font(Theme.lyricFont(script, size: 11))
                        .foregroundStyle(settings.cardStyle.secondaryColor.opacity(0.7)).lineLimit(1)
                }
            }
            .multilineTextAlignment(.center)
            .padding(14)
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private var placeholder: String {
        switch phase {
        case .listening: "Listening…"
        case .loadingLyrics: "Finding the words…"
        case .transcribing: "Translating what it hears…"
        default: "♪"
        }
    }

    @ViewBuilder private var background: some View {
        switch settings.cardStyle {
        case .glass:
            LinearGradient(colors: [Theme.indigo, Theme.dusk, Theme.rose.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .dark:
            Theme.midnight
        case .light:
            Theme.cream
        }
    }
}
