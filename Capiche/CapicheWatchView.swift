import SwiftUI
import UndersongCore

/// A YouTube video played inside Capiche, in YouTube's own player, with what's said in it
/// written out and translated underneath. Search, or paste a link (YouTube's Share › Copy link).
/// The player itself is the app's (`PlayerDock`): it keeps playing, smaller, on the other tabs.
struct CapicheWatchView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(LyricsPiPController.self) private var pip
    @Environment(UserSettings.self) private var settings
    /// Whether this tab is the one showing (it may host the floating window's preview then).
    var isShown: Bool
    /// A link pasted in Apps, to play.
    @Binding var link: String?

    @State private var query = ""
    @State private var results: [EmbeddedVideo] = []
    @State private var searching = false
    @State private var message: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PlayerDock.self) private var dock
    private var playing: EmbeddedVideo? { dock.video }
    private var player: YouTubePlayer { dock.player }
    /// A pasted link to a video YouTube only plays in its own app.
    @State private var onlyOnYouTube: String?
    @State private var openingYouTube = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlowBackground()
                if let playing {
                    watching(playing)
                } else {
                    picker
                }
            }
            .navigationTitle(playing == nil ? "Watch" : "")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                if playing != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            session.stop()
                            dock.video = nil
                        } label: {
                            Label("Videos", systemImage: "chevron.left")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { CapicheSettingsButton() }
            }
        }
        .onAppear {
            LaunchClock.shown("watch")
            takeLink()
        }
        .onChange(of: link) { _, _ in takeLink() }
        #if DEBUG
        // Its own task, so a redrawn tab can't cancel the test halfway.
        .onAppear {
            guard SimulatedPlay.watchID != nil, !Self.scriptStarted else { return }
            Self.scriptStarted = true
            Task { await runScriptedWatch() }
        }
        #endif
    }

    #if DEBUG
    nonisolated(unsafe) private static var scriptStarted = false

    /// Test builds on the Mac's Simulator: play UNDERSONG_WATCH_ID with captions, until
    /// UNDERSONG_WATCH_SECONDS (or its end), then stop (logging the transcript's scorecard).
    private func runScriptedWatch() async {
        guard let id = SimulatedPlay.watchID, playing == nil else { return }
        player.autoplayFrom = SimulatedPlay.watchStart
        // Silent: the captions come from the player, the sound isn't needed (and the Mac
        // may be on a call).
        player.startsMuted = SimulatedPlay.watchMuted
        guard let video = try? await YouTubeSearch.find("https://youtu.be/\(id)").first(where: { $0.id == id }) else {
            print("[Undersong] watch: couldn't look up \(id)")
            print("[Undersong] watch: done")
            return
        }
        print("[Undersong] watch: playing \(id), \(Int(video.duration)) s")
        SimulatedPlay.scriptedWatchPlaying = true
        defer { SimulatedPlay.scriptedWatchPlaying = false }
        await play(video)
        let end = SimulatedPlay.watchSeconds ?? (video.duration > 0 ? video.duration : .infinity)
        var lastTime = -1.0
        var movedAt = Date()
        var why = "cancelled"
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
            let t = player.time
            if t >= end - 0.5 { why = "reached \(Int(end)) s"; break }
            if player.state == .ended { why = "the video ended"; break }
            if player.problem != nil { why = "the player failed"; break }
            if t != lastTime {
                lastTime = t
                movedAt = Date()
            } else if Date().timeIntervalSince(movedAt) > 60 {
                why = "the video stopped moving"
                break
            }
        }
        print("[Undersong] watch: stopping at \(String(format: "%.1f", player.time)) s (\(why), state \(player.state), captions \(session.playerCaptionsFlowing ? "from the player" : "heard"))")
        if let problem = player.problem { print("[Undersong] watch: \(problem)") }
        session.stop()
        print("[Undersong] watch: done")
    }
    #endif

    private func takeLink() {
        guard let pasted = link else { return }
        link = nil
        query = pasted
        Task { await search() }
    }

    // MARK: Choosing a video

    private var picker: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.softInk)
                TextField("Search YouTube or paste a link", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
                if searching {
                    ProgressView().transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if query.isEmpty {
                    PasteButton(payloadType: String.self) { strings in
                        guard let pasted = strings.first else { return }
                        Task { @MainActor in
                            query = pasted
                            await search()
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.saffron)
                }
            }
            .animation(Motion.snappy, value: searching)
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
            if let message {
                Text(message).font(.footnote).foregroundStyle(Theme.softInk).padding(.horizontal)
                    .transition(.reveal(reduceMotion: reduceMotion))
            }
            if let onlyOnYouTube {
                openInYouTube(onlyOnYouTube).padding(.horizontal)
                    .transition(.card(reduceMotion: reduceMotion))
            }
            if results.isEmpty {
                if message == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "play.rectangle.on.rectangle").font(.system(size: 44)).foregroundStyle(Theme.accent)
                        Text("Watch with captions").font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
                        Text("Paste a YouTube link or search. The video plays here, and what's said in it is written out and translated underneath.")
                            .font(.subheadline).foregroundStyle(Theme.softInk).multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 48)
                    .riseIn()
                    .transition(.card(reduceMotion: reduceMotion))
                }
                Spacer()
            } else {
                List(results) { video in
                    Button { Task { await play(video) } } label: { row(video) }
                        .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .transition(.card(reduceMotion: reduceMotion))
            }
        }
        // Results, a message and the empty state come and go softly, not in a jump.
        .animation(Motion.respecting(reduceMotion, Motion.line), value: results.map(\.id))
        .animation(Motion.respecting(reduceMotion, Motion.line), value: message)
        .animation(Motion.respecting(reduceMotion, Motion.line), value: onlyOnYouTube)
        .padding(.top, 8)
        .readableWidth()
    }

    private func row(_ video: EmbeddedVideo) -> some View {
        HStack(spacing: 12) {
            // Thumbnails fade in as they load.
            AsyncImage(url: URL(string: video.thumbnail), transaction: Transaction(animation: Motion.fade)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill().transition(.opacity)
                } else {
                    Color.black.opacity(0.3)
                }
            }
            // YouTube's smallest for a thumbnail that starts a video: 120 by 70.
            .frame(width: 124, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(video.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(2)
                Text("\(video.channel) · \(Self.length(video.duration))").font(.caption).foregroundStyle(Theme.softInk).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    private static func length(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return }
        searching = true
        defer { searching = false }
        onlyOnYouTube = nil
        let pastedID = YouTubeSearch.videoID(in: text)
        do {
            let found = try await YouTubeSearch.find(text)
            results = found
            if let pastedID, found.isEmpty {
                // Its uploader keeps it to YouTube's own app: open it there, captions floating.
                message = "This video only plays in YouTube's own app."
                onlyOnYouTube = pastedID
            } else {
                message = found.isEmpty ? "No videos found that can be played in other apps." : nil
            }
            // A pasted link: play it straight away.
            if pastedID != nil, let video = found.first { await play(video) }
        } catch YouTubeSearch.Failure.busy {
            message = "YouTube searches are used up for today. Paste a video's link instead (Share › Copy link in YouTube)."
        } catch {
            message = "Couldn't reach YouTube. Check your connection and try again."
            if let pastedID { onlyOnYouTube = pastedID }
        }
    }

    private func play(_ video: EmbeddedVideo) async {
        onlyOnYouTube = nil
        dock.video = video
        print("[Undersong] watch: captions for \"\(video.title)\" by \(video.channel), \(Int(video.duration)) s")
        // Captions named after the video (a surah in its title is followed from the start).
        if session.isActive { session.stop() }
        await session.start(captions: true, title: video.title, fromPlayer: true)
    }

    /// The video opened in YouTube's own app, with the captions in the floating window.
    private func openInYouTube(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard !openingYouTube, let app = URL(string: "youtube://watch?v=\(id)"),
                      let web = URL(string: "https://www.youtube.com/watch?v=\(id)") else { return }
                openingYouTube = true
                Task {
                    message = await CapicheLauncher.caption(andOpen: app, fallback: web, title: nil, session: session, pip: pip)
                    openingYouTube = false
                }
            } label: {
                HStack {
                    if openingYouTube { ProgressView().tint(Theme.ink) } else { Image(systemName: "pip.enter") }
                    Text("Open in YouTube with the captions floating")
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            // The floating window opens from its preview, which has to be on screen.
            if isShown {
                PiPLayerView(controller: pip)
                    .aspectRatio(pip.frameSize.width / pip.frameSize.height, contentMode: .fit)
                    .frame(maxHeight: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .onAppear { if !session.isActive { pip.render(session: session, settings: settings) } }
            }
            if let problem = pip.problem {
                Text(problem).font(.caption).foregroundStyle(Theme.saffron)
            }
        }
    }

    // MARK: Watching

    private func watching(_ video: EmbeddedVideo) -> some View {
        WatchLayout {
            // The player shows here (see PlayerDock), with the app's own play button under it.
            PlayerSlot()
            PlayerControlsRow(player: player, video: video)
            if let problem = player.problem {
                VStack(spacing: 8) {
                    Text(problem).font(.footnote).foregroundStyle(Theme.softInk)
                    // Its uploader keeps it to YouTube's own app (errors 101 and 150).
                    if problem.contains("only be played on YouTube") { openInYouTube(video.id) }
                }
                .padding()
            }
            if !session.isActive {
                if case .failed(let why) = session.phase {
                    Text(why).font(.footnote).foregroundStyle(Theme.saffron)
                        .multilineTextAlignment(.center).padding(.horizontal).padding(.top, 10)
                }
                Button {
                    Task { await session.start(captions: true, title: video.title, fromPlayer: true) }
                } label: {
                    Label("Captions are off: turn them on", systemImage: "captions.bubble")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(SecondaryButtonStyle())
                .padding(.top, 10)
            }
        } words: {
            if session.lyrics?.lines.isEmpty == false {
                KaraokeFullView(embedded: true)
            } else {
                VStack(spacing: 8) {
                    if session.isActive {
                        Text(session.statusLine ?? "Listening…").font(.subheadline).foregroundStyle(Theme.softInk)
                        Text(session.micRefused
                             ? "Capiche Live can't use the microphone, so only a video's own captions are written out. To caption the rest, turn the microphone on in Settings › Capiche Live."
                             : "Capiche Live hears the video through the speaker: keep the sound up. With headphones in, start screen reading below so it hears the video's own sound.")
                            .font(.caption).foregroundStyle(Theme.softInk.opacity(0.8))
                    }
                }
                .multilineTextAlignment(.center)
                .padding()
                ScreenReadingCard().padding(.horizontal)
                Spacer()
            }
        }
    }
}
