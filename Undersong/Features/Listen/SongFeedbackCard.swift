import SwiftUI
import UndersongCore

/// What can go wrong with a song's lyrics, as the listener picks it after a thumbs down.
enum FeedbackIssue: String, CaseIterable, Identifiable, Codable {
    case wrongSong = "wrong_song"
    case wrongLyrics = "wrong_lyrics"
    case tooEarly = "too_early"
    case tooLate = "too_late"
    case outOfSync = "out_of_sync"
    case wrongTransliteration = "wrong_transliteration"
    case wrongTranslation = "wrong_translation"
    case missedMashupSwitch = "missed_mashup_switch"
    case slowToFind = "slow_to_find"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .wrongSong: "Wrong song"
        case .wrongLyrics: "Wrong lyrics"
        case .tooEarly: "Lyrics ahead of the singing"
        case .tooLate: "Lyrics behind the singing"
        case .outOfSync: "Lyrics jumped around"
        case .wrongTransliteration: "Spelling wrong"
        case .wrongTranslation: "Translation wrong"
        case .missedMashupSwitch: "Missed a song change"
        case .slowToFind: "Took too long to find"
        }
    }
}

/// The song that just finished, waiting for a thumbs up or down.
struct SongToRate: Identifiable, Equatable {
    let id = UUID()
    var identity: SongIdentity
    var videoTitle: String?
    var source: String?
    var recordID: Int?
    var mashup: Bool
}

/// "How were the lyrics?" after a song: a thumbs up, or a thumbs down with what went wrong.
struct SongFeedbackCard: View {
    @Environment(LyricsSession.self) private var session
    let song: SongToRate
    @State private var down = false
    @State private var picked: Set<FeedbackIssue> = []
    @State private var other = ""
    @State private var sent = false
    @FocusState private var typing: Bool

    private var issues: [FeedbackIssue] {
        FeedbackIssue.allCases.filter { $0 != .missedMashupSwitch || song.mashup }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if sent {
                Label("Thanks, that helps fix it.", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            } else {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("How were the lyrics?").font(.headline).foregroundStyle(Theme.cream)
                        Text(song.mashup ? (song.videoTitle ?? song.identity.title) : song.identity.title)
                            .font(.subheadline).foregroundStyle(Theme.softInk).lineLimit(1)
                    }
                    Spacer()
                    Button { session.dismissRating() } label: {
                        Image(systemName: "xmark").font(.caption.weight(.bold)).padding(6)
                    }
                    .foregroundStyle(Theme.softInk)
                    .accessibilityLabel("Not now")
                }
                if !down {
                    HStack(spacing: 12) {
                        thumb("hand.thumbsup.fill", "Good") { session.rateSong(song, good: true, issues: [], note: nil); finish() }
                        thumb("hand.thumbsdown.fill", "Had a problem") { withAnimation { down = true } }
                    }
                } else {
                    Text("What went wrong? (optional)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.cream)
                    IssueChips(issues: issues, picked: $picked)
                    TextField("Other: tell us exactly what was wrong", text: $other, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($typing)
                        .padding(10)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(Theme.cream)
                    HStack {
                        Button("Skip") { session.rateSong(song, good: false, issues: [], note: nil); finish() }
                            .foregroundStyle(Theme.softInk)
                        Spacer()
                        Button {
                            let note = other.trimmingCharacters(in: .whitespacesAndNewlines)
                            session.rateSong(song, good: false, issues: Array(picked), note: note.isEmpty ? nil : note)
                            finish()
                        } label: {
                            Text("Send").font(.subheadline.weight(.bold)).padding(.horizontal, 18).padding(.vertical, 8)
                                .background(Theme.accent, in: Capsule()).foregroundStyle(Theme.midnight)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 20))
    }

    private func thumb(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(.white.opacity(0.1), in: Capsule())
                .foregroundStyle(Theme.cream)
        }
    }

    private func finish() {
        typing = false
        withAnimation { sent = true }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            session.dismissRating(song)
        }
    }
}

/// The issue choices as tappable chips that wrap onto new lines.
private struct IssueChips: View {
    let issues: [FeedbackIssue]
    @Binding var picked: Set<FeedbackIssue>

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(issues) { issue in
                let on = picked.contains(issue)
                Button {
                    if on { picked.remove(issue) } else { picked.insert(issue) }
                } label: {
                    Text(issue.label)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .background(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.1)), in: Capsule())
                        .foregroundStyle(on ? Theme.midnight : Theme.cream)
                }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
