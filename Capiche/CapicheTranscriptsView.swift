import SwiftData
import SwiftUI
import UndersongCore

/// Everything Capiche has written out, newest first. Each is saved line by line as it's
/// said (see `LyricsSession.keepCaptions`), so a conversation is here even if the app was
/// closed or stopped halfway.
struct CapicheTranscriptsView: View {
    @Query(sort: \SavedSong.lastPlayed, order: .reverse) private var transcripts: [SavedSong]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""

    private var shown: [SavedSong] {
        let wanted = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return transcripts }
        return transcripts.filter { saved in
            saved.title.localizedCaseInsensitiveContains(wanted)
                || (saved.lyrics?.lines ?? []).contains {
                    $0.text.localizedCaseInsensitiveContains(wanted) || ($0.translation ?? "").localizedCaseInsensitiveContains(wanted)
                }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlowBackground()
                if transcripts.isEmpty {
                    ContentUnavailableView {
                        Label("No transcripts yet", systemImage: "text.alignleft")
                    } description: {
                        Text("Everything Capiche Live writes out is saved here line by line, as it's said.")
                    }
                } else {
                    List {
                        ForEach(shown) { saved in
                            NavigationLink { TranscriptView(saved: saved) } label: { TranscriptRow(saved: saved) }
                                .listRowBackground(Color.white.opacity(0.04))
                        }
                        .onDelete { offsets in
                            let doomed = offsets.map { shown[$0] }
                            for saved in doomed { modelContext.delete(saved) }
                            try? modelContext.save()
                        }
                    }
                    .scrollContentBackground(.hidden)
                    // Rows slide together as a search narrows them.
                    .animation(Motion.respecting(reduceMotion, Motion.line), value: search)
                    .readableWidth()
                    .searchable(text: $search, prompt: "Search transcripts")
                }
            }
            .navigationTitle("Transcripts")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { CapicheSettingsButton() } }
        }
    }
}

private struct TranscriptRow: View {
    let saved: SavedSong

    var body: some View {
        let lines = (saved.lyrics?.lines ?? []).filter { !$0.text.isEmpty }
        VStack(alignment: .leading, spacing: 4) {
            Text(saved.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            Text(TranscriptView.when(saved) + " · " + (lines.count == 1 ? "1 line" : "\(lines.count) lines"))
                .font(.caption).foregroundStyle(Theme.softInk)
            if let first = lines.first {
                Text(first.translation ?? first.text).font(.caption).foregroundStyle(Theme.softInk.opacity(0.8)).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

/// One transcript: every line with its translation, to read, copy or share.
struct TranscriptView: View {
    let saved: SavedSong
    @Environment(UserSettings.self) private var settings
    @State private var copied = false

    private var lines: [LyricLine] { (saved.lyrics?.lines ?? []).filter { !$0.text.isEmpty } }

    var body: some View {
        let written = lines
        ZStack {
            GlowBackground()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    header
                    ForEach(written) { line in row(line) }
                    if written.isEmpty {
                        Text("Nothing was written out.").font(.subheadline).foregroundStyle(Theme.softInk)
                    }
                }
                .padding(20)
                .readableWidth()
            }
        }
        .navigationTitle(saved.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = plainText
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .sensoryFeedback(.success, trigger: copied) { _, now in now }
                // The tick stays a moment, then it's ready to copy again.
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.6))
                    withAnimation(Motion.snappy) { copied = false }
                }
                .animation(Motion.snappy, value: copied)
                .accessibilityLabel(copied ? "Copied" : "Copy the transcript")
                ShareLink(item: plainText, subject: Text(saved.title)) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share the transcript")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(saved.title).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
            Text(Self.when(saved) + (languages.map { " · " + $0 } ?? "")).font(.footnote).foregroundStyle(Theme.softInk)
        }
    }

    /// "Turkish → English".
    private var languages: String? {
        let target = SongLanguage(rawValue: saved.targetLanguageCode)
        guard let spoken = saved.lyrics?.language else { return target.map { "into \($0.displayName)" } }
        guard let target, target != spoken else { return spoken.displayName }
        return "\(spoken.displayName) → \(target.displayName)"
    }

    private func row(_ line: LyricLine) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Self.text(line.text, font: .body.weight(.semibold), color: Theme.ink)
            if settings.showKaraoke, let latin = line.transliteration, !latin.isEmpty, latin != line.text {
                Self.text(latin, font: .subheadline.italic(), color: Theme.softInk)
            }
            if let translation = line.translation, !translation.isEmpty, translation != line.text {
                Self.text(translation, font: .subheadline, color: Theme.saffron.opacity(0.9))
            }
        }
        .textSelection(.enabled)
    }

    /// Right to left for Arabic, Urdu and Farsi.
    private static func text(_ string: String, font: Font, color: Color) -> some View {
        let rtl = Script.detect(in: string).isRightToLeft
        return Text(string).font(font).foregroundStyle(color)
            .multilineTextAlignment(rtl ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
    }

    /// Every line with its translation, for the clipboard or sharing.
    private var plainText: String {
        let body = lines.map { line in
            [line.text, line.translation.flatMap { $0.isEmpty || $0 == line.text ? nil : $0 }].compactMap { $0 }.joined(separator: "\n")
        }
        let head = saved.title + "\n" + Self.when(saved)
        return ([head] + body).joined(separator: "\n\n")
    }

    /// "Today, 3:40 PM · 12 min".
    static func when(_ saved: SavedSong) -> String {
        let day: String
        if Calendar.current.isDateInToday(saved.firstPlayed) {
            day = "Today, " + saved.firstPlayed.formatted(date: .omitted, time: .shortened)
        } else if Calendar.current.isDateInYesterday(saved.firstPlayed) {
            day = "Yesterday, " + saved.firstPlayed.formatted(date: .omitted, time: .shortened)
        } else {
            day = saved.firstPlayed.formatted(date: .abbreviated, time: .shortened)
        }
        let minutes = Int(saved.lastPlayed.timeIntervalSince(saved.firstPlayed) / 60)
        return minutes >= 1 ? "\(day) · \(minutes) min" : day
    }
}
