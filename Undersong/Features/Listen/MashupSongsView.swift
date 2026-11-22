import SwiftUI

/// "Songs in this mashup": type or paste the song names (one per line, or separated by
/// commas) and Undersong loads every song's lyrics up front, then follows along as each
/// part comes up. Works even when song recognition can't tell the parts apart.
struct MashupSongsView: View {
    @Environment(LyricsSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("Song names")
                } footer: {
                    Text("One per line or separated by commas, e.g. Tujhe Dekha To, Ho Gaya Hai Tujhko, Are Re Are. Paste a video's description if it lists the songs.")
                }
            }
            .navigationTitle("Songs in this mashup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Find lyrics") {
                        let names = text
                        dismiss()
                        Task { await session.useSongList(names) }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
