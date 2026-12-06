import SwiftUI
import UndersongCore

/// One lyric line plus its translation as a Stories-sized image with a small watermark.
/// Our main free growth loop; one line only, to keep quoting short.
struct ShareCardSheet: View {
    let line: LyricLine
    let song: SongIdentity?
    let script: Script
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                card.frame(width: 270, height: 480).clipShape(RoundedRectangle(cornerRadius: 24))
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                if let image = rendered {
                    ShareLink(item: image, preview: SharePreview(line.text, image: image)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, 40)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(GlowBackground())
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var rendered: Image? {
        let renderer = ImageRenderer(content: card.frame(width: 1080 / 3, height: 1920 / 3))
        renderer.scale = 3
        return renderer.uiImage.map { Image(uiImage: $0) }
    }

    private var card: some View {
        ZStack {
            GlowBackground()
            VStack(spacing: 18) {
                Spacer()
                // A smaller gap than the lyrics card's: two lines of Urdu read as one line
                // wrapped, not two lines far apart.
                Text(line.text)
                    .font(Theme.lyricFont(script, size: 30, weight: .semibold))
                    .lineSpacing(Theme.lineSpacing(script, size: 30) * 0.4)
                    .foregroundStyle(Theme.ink)
                if let t = line.transliteration, t != line.text {
                    Text(t).font(.system(size: 17, weight: .medium, design: .rounded)).foregroundStyle(Theme.accent)
                }
                if let tr = line.translation {
                    Text(tr).font(.system(size: 20, design: .rounded)).foregroundStyle(Theme.ink.opacity(0.85))
                }
                Spacer()
                if let song {
                    Text("\(song.title) · \(song.artist)").font(.caption).foregroundStyle(Theme.softInk)
                }
                if !subscriptions.entitlement.isPro {
                    Label("UnderSong", systemImage: "waveform").font(.caption.weight(.semibold)).foregroundStyle(Theme.softInk)
                }
            }
            .multilineTextAlignment(.center)
            .padding(28)
        }
    }
}
