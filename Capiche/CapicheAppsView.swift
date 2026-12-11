import SwiftUI
import UIKit
import UndersongCore

/// An app Capiche opens with the captions floating over it.
struct MediaApp: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let color: Color
    /// Opens the app itself.
    let appURL: String
    /// When the app isn't on this iPhone.
    let webURL: String
    /// In the host of the app's links (music.apple for music.apple.com).
    let linkWord: String

    /// The app a link belongs to: the most specific name in its host.
    static func of(_ url: URL) -> MediaApp? {
        guard let host = url.host?.lowercased() else { return nil }
        return all.filter { host.contains($0.linkWord) }.max { $0.linkWord.count < $1.linkWord.count }
    }

    static let all: [MediaApp] = [
        MediaApp(id: "youtube", name: "YouTube", symbol: "play.rectangle.fill", color: Color(red: 0.93, green: 0.2, blue: 0.2),
                 appURL: "youtube://", webURL: "https://m.youtube.com", linkWord: "youtube"),
        MediaApp(id: "spotify", name: "Spotify", symbol: "music.note.list", color: Color(red: 0.12, green: 0.78, blue: 0.4),
                 appURL: "spotify://", webURL: "https://open.spotify.com", linkWord: "spotify"),
        MediaApp(id: "soundcloud", name: "SoundCloud", symbol: "cloud.fill", color: Color(red: 1.0, green: 0.42, blue: 0.1),
                 appURL: "soundcloud://", webURL: "https://m.soundcloud.com", linkWord: "soundcloud"),
        MediaApp(id: "youtubemusic", name: "YouTube Music", symbol: "music.note", color: Color(red: 0.93, green: 0.2, blue: 0.2),
                 appURL: "youtubemusic://", webURL: "https://music.youtube.com", linkWord: "music.youtube"),
        MediaApp(id: "applemusic", name: "Apple Music", symbol: "music.quarternote.3", color: Color(red: 0.98, green: 0.24, blue: 0.4),
                 appURL: "music://", webURL: "https://music.apple.com", linkWord: "music.apple"),
        MediaApp(id: "podcasts", name: "Podcasts", symbol: "mic.fill", color: Color(red: 0.6, green: 0.35, blue: 0.95),
                 appURL: "podcasts://", webURL: "https://podcasts.apple.com", linkWord: "podcasts.apple"),
        MediaApp(id: "instagram", name: "Instagram", symbol: "camera.fill", color: Color(red: 0.85, green: 0.25, blue: 0.6),
                 appURL: "instagram://", webURL: "https://www.instagram.com", linkWord: "instagram"),
        MediaApp(id: "tiktok", name: "TikTok", symbol: "music.mic", color: Color(red: 0.2, green: 0.85, blue: 0.9),
                 appURL: "tiktok://", webURL: "https://www.tiktok.com", linkWord: "tiktok"),
    ]
}

/// Captions over another app: pick one (or paste a link) and it opens with what's said
/// written out and translated in the floating window over it.
struct CapicheAppsView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(UserSettings.self) private var settings
    @Environment(LyricsPiPController.self) private var pip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether this tab is the one showing (it hosts the floating window's preview then).
    var isShown: Bool
    /// A YouTube link pasted here: played in Watch.
    var openVideo: (String) -> Void

    @State private var link = ""
    @State private var opening: String?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ZStack {
                GlowBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Tap an app: it opens with what's said written out and translated in a floating window over it.")
                            .font(.subheadline).foregroundStyle(Theme.softInk)
                            .riseIn()
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(Array(MediaApp.all.enumerated()), id: \.element.id) { index, app in
                                Button { Task { await open(app) } } label: { tile(app) }
                                    .buttonStyle(PressableStyle())
                                    // The one opening stays bright; the rest wait, dimmed.
                                    .disabled(opening != nil && opening != app.id)
                                    // The tiles arrive one after another, row by row.
                                    .riseIn(delay: 0.05 + Double(index) * 0.035)
                            }
                        }
                        linkField.riseIn(delay: 0.35)
                        if let message {
                            Text(message).font(.footnote).foregroundStyle(Theme.saffron)
                                .transition(.reveal(reduceMotion: reduceMotion))
                        }
                        if session.isActive { listening.transition(.card(reduceMotion: reduceMotion)) }
                        preview
                    }
                    .animation(Motion.respecting(reduceMotion, Motion.line), value: message)
                    .animation(Motion.respecting(reduceMotion, Motion.line), value: session.isActive)
                    .padding(20)
                    .readableWidth()
                }
            }
            .navigationTitle("Apps")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { CapicheSettingsButton() } }
        }
        .onAppear {
            // Something in the preview before Listen starts.
            if !session.isActive { pip.render(session: session, settings: settings) }
        }
    }

    private func tile(_ app: MediaApp) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(app.color.opacity(0.9)).frame(width: 38, height: 38)
                if opening == app.id {
                    ProgressView().tint(.white)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else {
                    Image(systemName: app.symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .animation(Motion.snappy, value: opening == app.id)
            Text(app.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                .lineLimit(2).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityLabel("Open \(app.name) with captions")
    }

    private var linkField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(Theme.softInk)
                TextField("Paste a link from YouTube, Spotify, SoundCloud…", text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit { Task { await openLink(link) } }
                if link.isEmpty {
                    PasteButton(payloadType: String.self) { strings in
                        guard let pasted = strings.first else { return }
                        Task { @MainActor in
                            link = pasted
                            await openLink(pasted)
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.saffron)
                } else {
                    Button { Task { await openLink(link) } } label: { Image(systemName: "arrow.right.circle.fill").font(.title3) }
                        .accessibilityLabel("Open")
                }
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("A YouTube link plays in Watch, with the captions underneath. Other links open in their app with the captions floating.")
                .font(.caption2).foregroundStyle(Theme.softInk.opacity(0.8))
        }
    }

    private var listening: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.red.opacity(0.85)).frame(width: 8, height: 8)
            Text(pip.isActive ? "Captions on, floating" : "Captions on").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink)
            Spacer()
            Button("Stop") { session.stop() }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(Theme.saffron)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// The floating window has to be on screen to open: it doubles as its preview.
    @ViewBuilder
    private var preview: some View {
        if isShown {
            VStack(alignment: .leading, spacing: 8) {
                Text("Floating window").font(.caption.weight(.semibold)).foregroundStyle(Theme.softInk)
                PiPLayerView(controller: pip)
                    .aspectRatio(pip.frameSize.width / pip.frameSize.height, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.08)))
                Text("Drag the window anywhere, pinch to resize, or swipe it to the edge to hide it. Its buttons switch the translation and the English letters.")
                    .font(.caption2).foregroundStyle(Theme.softInk.opacity(0.8))
                if let problem = pip.problem {
                    Text(problem).font(.caption).foregroundStyle(Theme.saffron)
                }
            }
        }
    }

    private func open(_ app: MediaApp) async {
        guard opening == nil, let url = URL(string: app.appURL) else { return }
        opening = app.id
        defer { opening = nil }
        message = nil
        print("[Undersong] apps: opening \(app.name)")
        message = await CapicheLauncher.caption(andOpen: url, fallback: URL(string: app.webURL), title: app.name,
                                                session: session, pip: pip)
    }

    private func openLink(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        message = nil
        if YouTubeSearch.videoID(in: trimmed) != nil {
            link = ""
            openVideo(trimmed)
            return
        }
        // The link's own text: a share sheet's copy can carry words before it.
        guard let found = Self.firstLink(in: trimmed) else {
            message = "That doesn't look like a link. Copy it with the app's Share button, then paste it here."
            return
        }
        opening = "link"
        defer { opening = nil }
        let app = MediaApp.of(found)
        print("[Undersong] apps: opening a link on \(found.host ?? "?")")
        message = await CapicheLauncher.caption(andOpen: found, title: app?.name, session: session, pip: pip)
        if message == nil { link = "" }
    }

    static func firstLink(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        let url = detector.firstMatch(in: text, range: range)?.url
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return url
    }
}
