import SwiftData
import SwiftUI
import UndersongCore

/// Every song you've translated. Always free to replay, and works offline.
struct LibraryView: View {
    @Query(sort: \SavedSong.lastPlayed, order: .reverse) private var songs: [SavedSong]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var favouritesOnly = false

    var body: some View {
        NavigationStack {
            Group {
                if songs.isEmpty {
                    ContentUnavailableView("No songs yet", systemImage: "music.note.list",
                                           description: Text("Songs you translate are saved here, free to replay any time, even offline."))
                } else {
                    List {
                        ForEach(filtered) { song in
                            NavigationLink { SongDetailView(song: song) } label: { row(song) }
                                .swipeActions(edge: .leading) {
                                    Button { withAnimation(Motion.snappy) { song.isFavorite.toggle() } } label: {
                                        Label("Favourite", systemImage: song.isFavorite ? "heart.slash" : "heart")
                                    }
                                    .tint(Theme.rose)
                                }
                        }
                        .onDelete { offsets in
                            for i in offsets { modelContext.delete(filtered[i]) }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    // Rows slide together as a search or the favourites filter narrows them.
                    .animation(Motion.respecting(reduceMotion, Motion.line), value: search)
                    .animation(Motion.respecting(reduceMotion, Motion.line), value: favouritesOnly)
                    .readableWidth()
                    .searchable(text: $search)
                }
            }
            .background(GlowBackground())
            .navigationTitle("Library")
            // Small titles on every tab, as on Listen and Watch.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if songs.contains(where: \.isFavorite) {
                    Button { favouritesOnly.toggle() } label: {
                        Image(systemName: favouritesOnly ? "heart.fill" : "heart")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .sensoryFeedback(.selection, trigger: favouritesOnly)
                    .accessibilityLabel(favouritesOnly ? "Show all songs" : "Show favourites only")
                }
            }
        }
    }

    private var filtered: [SavedSong] {
        let pool = favouritesOnly ? songs.filter(\.isFavorite) : songs
        guard !search.isEmpty else { return pool }
        return pool.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.artist.localizedCaseInsensitiveContains(search) }
    }

    private func row(_ song: SavedSong) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.headline)
                Text(song.artist).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if song.isFavorite {
                Image(systemName: "heart.fill").foregroundStyle(Theme.rose)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .animation(Motion.respecting(reduceMotion, .bouncy(duration: 0.35)), value: song.isFavorite)
    }
}

struct SongDetailView: View {
    let song: SavedSong
    @Environment(LyricsSession.self) private var session
    @Environment(UserSettings.self) private var settings

    var body: some View {
        let lyrics = song.lyrics
        let script = lyrics?.script ?? .latin
        ScrollView {
            VStack(spacing: 22) {
                Button {
                    Task { await session.open(song) }
                } label: { Label("Sing along", systemImage: "music.mic") }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, 40)

                ForEach(lyrics?.lines ?? []) { line in
                    VStack(spacing: 6) {
                        Text(line.text).font(Theme.lyricFont(script, size: 22, weight: .semibold))
                            .lineSpacing(Theme.lineSpacing(script, size: 22))
                            .foregroundStyle(Theme.ink)
                        if settings.showKaraoke, let t = line.transliteration, t != line.text {
                            Text(t).font(.system(.callout, design: .rounded)).foregroundStyle(Theme.accent)
                        }
                        if let tr = line.translation {
                            Text(tr).font(.system(.body, design: .rounded)).foregroundStyle(Theme.softInk)
                        }
                        if let note = line.note {
                            Label(note, systemImage: "lightbulb")
                                .font(.system(.footnote, design: .rounded))
                                .foregroundStyle(Theme.softInk.opacity(0.9))
                                .labelStyle(NoteLabelStyle())
                        }
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(24)
            .readableWidth()
        }
        .background(GlowBackground())
        .navigationTitle(song.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { song.isFavorite.toggle() } label: {
                Image(systemName: song.isFavorite ? "heart.fill" : "heart").foregroundStyle(Theme.rose)
                    .contentTransition(.symbolEffect(.replace))
                    // A little beat as it's favourited.
                    .symbolEffect(.bounce, value: song.isFavorite)
            }
            .sensoryFeedback(trigger: song.isFavorite) { _, on in on ? SensoryFeedback.success : .selection }
            .accessibilityLabel(song.isFavorite ? "Remove from favourites" : "Add to favourites")
        }
    }
}
