import ActivityKit
import Foundation
import UndersongCore

/// Current line on the Lock Screen and in the Dynamic Island.
@MainActor
final class LiveActivityManager {
    private var activity: Activity<LyricsActivityAttributes>?
    private var lastState: LyricsActivityAttributes.ContentState?

    var isAvailable: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func start(song: SongIdentity) {
        guard isAvailable else { return }
        end()
        let state = LyricsActivityAttributes.ContentState(line: "♪", translation: nil, transliteration: nil,
                                                          isRightToLeft: false, isListening: true)
        activity = try? Activity.request(attributes: LyricsActivityAttributes(songTitle: song.title, artist: song.artist),
                                         content: ActivityContent(state: state, staleDate: nil))
    }

    func update(line: LyricLine, script: Script, listening: Bool) {
        guard let activity else { return }
        let state = LyricsActivityAttributes.ContentState(line: line.text.isEmpty ? "♪ \(MusicBreakView.label)" : line.text,
                                                          translation: line.translation,
                                                          transliteration: line.transliteration,
                                                          isRightToLeft: script.isRightToLeft,
                                                          isListening: listening)
        guard state != lastState else { return }
        lastState = state
        Task { await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(60))) }
    }

    /// Instrumental break: a music note, with the next line as a faint preview.
    func showBreak(next: LyricLine?, listening: Bool) {
        guard let activity else { return }
        let state = LyricsActivityAttributes.ContentState(line: "♪ · · ·",
                                                          translation: next.map { "Next: \($0.translation ?? $0.text)" },
                                                          transliteration: nil,
                                                          isRightToLeft: false,
                                                          isListening: listening)
        guard state != lastState else { return }
        lastState = state
        Task { await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(60))) }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}
