import SwiftUI
import UniformTypeIdentifiers

/// "Bring your own lyrics": paste text or import an .lrc file; Undersong aligns and translates it.
struct PasteLyricsView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var text = ""
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Song title", text: $title)
                    TextField("Artist", text: $artist)
                }
                Section {
                    TextEditor(text: $text).frame(minHeight: 220)
                } header: {
                    Text("Lyrics")
                } footer: {
                    Text("Paste lyrics in any script, or import a synced .lrc file. UnderSong listens to keep them in time and translates each line. Your lyrics stay on this \(Device.name).\n\nFor a mashup, paste its song list with times (\"Song: 0:22 - 1:05\"): UnderSong switches to each song as the video reaches it.")
                }
                Button("Import .lrc file", systemImage: "doc.badge.plus") { importing = true }
            }
            .navigationTitle("Your lyrics")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Translate") {
                        let (t, a, l) = (title, artist, text)
                        dismiss()
                        Task { await session.usePastedLyrics(l, title: t, artist: a) }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]) { result in
                guard case .success(let url) = result, url.startAccessingSecurityScopedResource() else { return }
                defer { url.stopAccessingSecurityScopedResource() }
                text = (try? String(contentsOf: url, encoding: .utf8)) ?? text
                if title.isEmpty { title = url.deletingPathExtension().lastPathComponent }
            }
        }
    }
}
