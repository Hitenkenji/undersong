import SwiftUI
import UndersongCore

/// Full-screen karaoke: every line, the current one big and glowing, auto-scrolling.
struct KaraokeFullView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(UserSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            GlowBackground()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 26) {
                        Color.clear.frame(height: 120)
                        ForEach(session.lyrics?.lines ?? []) { line in
                            row(session.display(line)).id(line.id)
                        }
                        Color.clear.frame(height: 300)
                    }
                    .padding(.horizontal, 24)
                }
                .scrollIndicators(.hidden)
                .onChange(of: session.position?.isBreak == true ? session.position?.upcomingLineIndex : session.position?.lineIndex) { _, index in
                    guard let index else { return }
                    withAnimation(.spring(duration: 0.6)) { proxy.scrollTo(index, anchor: .center) }
                }
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).padding(12).background(.ultraThinMaterial, in: Circle())
            }
            .padding()
        }
    }

    @ViewBuilder private func row(_ line: LyricLine) -> some View {
        let isBreak = session.position?.isBreak == true
        let current = !isBreak && line.id == session.position?.lineIndex
        let past = line.id < (session.position?.lineIndex ?? -1) || (isBreak && line.id == session.position?.lineIndex)
        VStack(spacing: 8) {
            if settings.showOriginal {
                KaraokeText(line: line,
                            wordIndex: current ? (session.position?.wordIndex ?? -1) : (past ? .max : -1),
                            script: session.script,
                            size: (current ? 30 : 22) * settings.textScale,
                            baseColor: Theme.softInk.opacity(current ? 0.7 : 0.45),
                            litColor: current ? Theme.ink : Theme.softInk)
            }
            if settings.showKaraoke, let t = line.transliteration, t != line.text {
                Text(t).font(.system(size: (current ? 19 : 15) * settings.textScale, weight: .medium, design: .rounded))
                    .foregroundStyle(current ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.softInk.opacity(0.5)))
            }
            if settings.showTranslation, let tr = line.translation {
                Text(tr).font(.system(size: (current ? 18 : 14) * settings.textScale, design: .rounded))
                    .foregroundStyle(Theme.ink.opacity(current ? 0.9 : 0.4))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .scaleEffect(current ? 1 : 0.96)
        .animation(.spring(duration: 0.4), value: current)
    }
}
