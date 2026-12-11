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
    /// A remix's timing, worked out while it played, that the listener can share.
    var timing: LRCLIBPublisher.Submission? = nil
}

/// "How were the lyrics?" after a song: a thumbs up, or a thumbs down with what went wrong.
struct SongFeedbackCard: View {
    @Environment(LyricsSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let song: SongToRate
    @State private var down = false
    @State private var picked: Set<FeedbackIssue> = []
    @State private var other = ""
    @State private var sent = false
    /// After a thumbs up on a remix with its own timing: offer to share it.
    @State private var offeringShare = false
    @State private var sharing: ShareState?
    private enum ShareState { case working, done, failed }
    @FocusState private var typing: Bool

    private var issues: [FeedbackIssue] {
        FeedbackIssue.allCases.filter { $0 != .missedMashupSwitch || song.mashup }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if offeringShare {
                shareTiming
                    .transition(.reveal(reduceMotion: reduceMotion))
            } else if sent {
                Label("Thanks, that helps fix it.", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .transition(.reveal(reduceMotion: reduceMotion))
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
                        thumb("hand.thumbsup.fill", "Good") {
                            session.rateSong(song, good: true, issues: [], note: nil)
                            if song.timing != nil { withAnimation(lineMotion) { offeringShare = true } } else { finish() }
                        }
                        thumb("hand.thumbsdown.fill", "Had a problem") { withAnimation(lineMotion) { down = true } }
                    }
                    .transition(.opacity)
                } else {
                    Group {
                        Text("What went wrong? (optional)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.cream)
                        IssueChips(issues: issues, picked: $picked)
                        TextField("Other: tell us exactly what was wrong", text: $other, axis: .vertical)
                            .lineLimit(1...4)
                            .focused($typing)
                            .padding(10)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(Theme.cream)
                    }
                    .transition(.reveal(reduceMotion: reduceMotion))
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
                        .buttonStyle(PressableStyle())
                    }
                    .transition(.reveal(reduceMotion: reduceMotion))
                }
            }
        }
        .padding(16)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 20))
        .sensoryFeedback(.success, trigger: sent) { _, now in now }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: down) { _, now in now }
        .sensoryFeedback(trigger: sharing) { _, now in
            switch now {
            case .done: return .success
            case .failed: return .warning
            default: return nil
            }
        }
    }

    private var lineMotion: Animation { Motion.respecting(reduceMotion, Motion.line) }

    /// No lyrics site has this remix in time: Undersong worked its timing out by ear, and
    /// the listener can give it to LRCLIB so everyone after gets it straight away.
    @ViewBuilder private var shareTiming: some View {
        switch sharing {
        case .done:
            Label("Shared. Everyone who plays this remix now gets it in time.", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                .transition(.reveal(reduceMotion: reduceMotion))
        case .failed:
            Label("Couldn't share it this time.", systemImage: "exclamationmark.circle")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.softInk)
                .transition(.reveal(reduceMotion: reduceMotion))
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text("Share this remix's timing?").font(.headline).foregroundStyle(Theme.cream)
                Text("No lyrics site has this remix in time. UnderSong worked it out as it played. Sharing sends the song's name, the video's length and the timed lines to LRCLIB, the free lyrics library, so everyone gets this remix in time.")
                    .font(.caption).foregroundStyle(Theme.softInk)
            }
            HStack {
                Button("Not now") { withAnimation(lineMotion) { offeringShare = false }; finish() }
                    .foregroundStyle(Theme.softInk)
                Spacer()
                Button {
                    sharing = .working
                    Task {
                        let ok = await session.shareTiming(song)
                        withAnimation(lineMotion) { sharing = ok ? .done : .failed }
                        try? await Task.sleep(for: .seconds(2.5))
                        session.dismissRating(song)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if sharing == .working {
                            ProgressView().tint(Theme.midnight).transition(.scale(scale: 0.5).combined(with: .opacity))
                        }
                        Text(sharing == .working ? "Sharing…" : "Share").font(.subheadline.weight(.bold))
                            .contentTransition(.opacity)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(Theme.accent, in: Capsule()).foregroundStyle(Theme.midnight)
                    .animation(Motion.snappy, value: sharing == .working)
                }
                .buttonStyle(PressableStyle())
                .disabled(sharing == .working)
            }
        }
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
        .buttonStyle(PressableStyle())
    }

    private func finish() {
        typing = false
        withAnimation(lineMotion) { sent = true }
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
                        .animation(Motion.snappy, value: on)
                }
                .buttonStyle(PressableStyle(scale: 0.94))
                .sensoryFeedback(.selection, trigger: on)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
