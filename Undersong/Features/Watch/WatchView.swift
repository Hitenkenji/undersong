import SwiftUI
import UndersongCore

/// Play a YouTube video inside Undersong, in YouTube's own player, with its lyrics in time
/// below it. Search, or paste a link (YouTube's Share › Copy link). The player itself is
/// the app's (`PlayerDock`): it keeps playing, smaller, on the other tabs.
struct WatchView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(PlayerDock.self) private var dock
    @State private var query = ""
    @State private var results: [EmbeddedVideo] = []
    @State private var searching = false
    @State private var message: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var playing: EmbeddedVideo? { dock.video }
    private var player: YouTubePlayer { dock.player }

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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if playing != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            session.stopWatching()
                            dock.video = nil
                        } label: {
                            Label("Videos", systemImage: "chevron.left")
                        }
                    }
                }
            }
        }
        .onAppear {
            player.onTime = { time, isPlaying in session.embeddedPlayer(time: time, playing: isPlaying) }
            // YouTube's own captions in the player: the words as they're said.
            player.onCaption = { text, time in session.playerCaption(text, videoTime: time) }
            player.onCaptionTracks = { session.playerCaptionTracks($0) }
        }
        #if DEBUG
        // Its own task, so a redrawn tab can't cancel the test halfway.
        .onAppear {
            guard SimulatedPlay.watchID != nil, !Self.scriptStarted else { return }
            Self.scriptStarted = true
            Task { await runScriptedWatch() }
        }
        .onDisappear { if SimulatedPlay.watchID != nil { print("[Undersong] watch: the Watch tab went away") } }
        #endif
    }

    #if DEBUG
    nonisolated(unsafe) private static var scriptStarted = false

    /// Test builds on the Mac's Simulator: play UNDERSONG_WATCH_ID by itself, make the
    /// seeks asked for, then stop (logging the scorecard). See SimulatedPlay.
    private func runScriptedWatch() async {
        guard let id = SimulatedPlay.watchID, playing == nil else { return }
        player.autoplayFrom = SimulatedPlay.watchStart
        // Silent: the captions come from the player, the sound isn't needed (and the Mac
        // may be on a call).
        player.startsMuted = SimulatedPlay.watchMuted
        // As a link, so it's looked up by id (a bare id is searched as words, and "-…" excludes them).
        guard let video = try? await YouTubeSearch.find("https://youtu.be/\(id)").first(where: { $0.id == id }) else {
            print("[Undersong] watch: couldn't look up \(id)")
            print("[Undersong] watch: done")
            return
        }
        print("[Undersong] watch: playing \(id), \(Int(video.duration)) s")
        SimulatedPlay.scriptedWatchPlaying = true
        defer { SimulatedPlay.scriptedWatchPlaying = false }
        await play(video)
        var seeks = SimulatedPlay.watchSeeks
        let end = SimulatedPlay.watchSeconds ?? (video.duration > 0 ? video.duration : .infinity)
        var lastTime = -1.0
        var movedAt = Date()
        var why = "cancelled"
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
            let t = player.time
            if let seek = seeks.first, t >= seek.at {
                seeks.removeFirst()
                print("[Undersong] watch: seek \(seek.at)>\(seek.to)")
                player.seek(to: seek.to)
            }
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
        print("[Undersong] watch: stopping at \(String(format: "%.1f", player.time)) s (\(why), state \(player.state), session \(session.isActive ? "on" : "off"))")
        if let problem = player.problem { print("[Undersong] watch: \(problem)") }
        session.stopWatching()
        print("[Undersong] watch: done")
    }
    #endif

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
                if searching { ProgressView().transition(.scale(scale: 0.6).combined(with: .opacity)) }
            }
            .animation(Motion.snappy, value: searching)
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
            if let message {
                Text(message).font(.footnote).foregroundStyle(Theme.softInk).padding(.horizontal)
                    .transition(.reveal(reduceMotion: reduceMotion))
            }
            if results.isEmpty {
                // Nothing searched yet: what this is for, near the search field rather than at
                // the bottom of an empty list.
                if message == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "play.rectangle.on.rectangle").font(.system(size: 44)).foregroundStyle(Theme.accent)
                        Text("Watch with the lyrics").font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
                        Text("Search for a song or paste a YouTube link. It plays here in YouTube's own player, with the lyrics in time underneath.")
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
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await YouTubeSearch.find(text)
            results = found
            message = found.isEmpty ? "No videos found that can be played in other apps." : nil
            // A pasted link: play it straight away.
            if YouTubeSearch.videoID(in: text) != nil, let video = found.first { await play(video) }
        } catch YouTubeSearch.Failure.busy {
            message = "YouTube searches are used up for today. Paste a video's link instead (Share › Copy link in YouTube)."
        } catch {
            message = "Couldn't reach YouTube. Check your connection and try again."
        }
    }

    private func play(_ video: EmbeddedVideo) async {
        dock.video = video
        await session.watch(video)
    }

    // MARK: Watching

    private func watching(_ video: EmbeddedVideo) -> some View {
        WatchLayout {
            // The player shows here (see PlayerDock), with the app's own play button under it.
            PlayerSlot()
            PlayerControlsRow(player: player, video: video)
            if let problem = player.problem {
                Text(problem).font(.footnote).foregroundStyle(Theme.softInk).padding()
            }
        } words: {
            if session.timingTaps != nil {
                // Done plays the timed part back, a few seconds before its first line.
                TimingView(player: player) { start in
                    if let start { player.seek(to: max(0, start - 3)) }
                    player.play()
                }
            } else if session.lyrics != nil {
                if let reward = session.timingReward {
                    TimingRewardCard(reward: reward, isPro: subscriptions.entitlement.isPro) {
                        withAnimation { session.timingReward = nil }
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                KaraokeFullView(embedded: true)
                if session.canTimeVideo, session.timingReward == nil {
                    // Lyrics off for this video (a remix, a trimmed upload): time it by tapping along.
                    Button {
                        session.startTiming()
                    } label: {
                        Label("Lyrics off? Tap along to fix them and earn free songs", systemImage: "hand.tap")
                            .font(.footnote)
                    }
                    .buttonStyle(.borderless)
                    .tint(Theme.softInk)
                    .padding(.bottom, 6)
                }
            } else {
                VStack(spacing: 8) {
                    if let status = session.statusLine { Text(status).font(.subheadline).foregroundStyle(Theme.softInk) }
                }
                .multilineTextAlignment(.center)
                .padding()
                Spacer()
            }
        }
    }
}
