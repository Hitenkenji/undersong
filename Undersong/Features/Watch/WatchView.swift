import SwiftUI
import UndersongCore

/// Play a YouTube video inside Undersong, in YouTube's own player, with its lyrics in time
/// below it. Search, or paste a link (YouTube's Share › Copy link).
struct WatchView: View {
    @Environment(LyricsSession.self) private var session
    @State private var query = ""
    @State private var results: [EmbeddedVideo] = []
    @State private var searching = false
    @State private var message: String?
    @State private var playing: EmbeddedVideo?
    @State private var player = YouTubePlayer()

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
                            playing = nil
                        } label: {
                            Label("Videos", systemImage: "chevron.left")
                        }
                    }
                }
            }
        }
        .onAppear {
            player.onTime = { time, isPlaying in session.embeddedPlayer(time: time, playing: isPlaying) }
        }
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
                if searching { ProgressView() }
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
            if let message {
                Text(message).font(.footnote).foregroundStyle(Theme.softInk).padding(.horizontal)
            }
            List(results) { video in
                Button { Task { await play(video) } } label: { row(video) }
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            if results.isEmpty, message == nil {
                Text("Videos play here in YouTube's own player, with the lyrics in time underneath.")
                    .font(.footnote).foregroundStyle(Theme.softInk).multilineTextAlignment(.center).padding()
                Spacer()
            }
        }
        .padding(.top, 8)
    }

    private func row(_ video: EmbeddedVideo) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: video.thumbnail)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.black.opacity(0.3)
            }
            .frame(width: 112, height: 63)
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
        playing = video
        await session.watch(video)
    }

    // MARK: Watching

    private func watching(_ video: EmbeddedVideo) -> some View {
        VStack(spacing: 0) {
            YouTubePlayerView(player: player, videoID: video.id)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity)
            if let problem = player.problem {
                Text(problem).font(.footnote).foregroundStyle(Theme.softInk).padding()
            }
            if session.lyrics != nil {
                KaraokeFullView(embedded: true)
            } else {
                VStack(spacing: 8) {
                    if let status = session.statusLine { Text(status).font(.subheadline).foregroundStyle(Theme.softInk) }
                    Text("Video by \(video.channel) on YouTube").font(.caption).foregroundStyle(Theme.softInk.opacity(0.7))
                }
                .multilineTextAlignment(.center)
                .padding()
                Spacer()
            }
        }
    }
}
