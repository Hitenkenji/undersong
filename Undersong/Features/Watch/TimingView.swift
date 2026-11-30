import SwiftUI
import UndersongCore

/// Timing a video by hand, in the app's own player: tap "Now" as each line starts. A remix
/// sings the lines in its own order, so any line can be picked as the next one, and "No
/// singing" marks the remix's own beat. The taps become this video's timing map.
struct TimingView: View {
    @Environment(LyricsSession.self) private var session
    /// Called with where the timed part starts, to play it back from there.
    var onFinished: (TimeInterval?) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 10) {
            Text("Tap **Now** as each line starts. Tap a line to make it the next one.")
                .font(.footnote)
                .foregroundStyle(Theme.softInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
                .padding(.top, 8)
            ScrollViewReader { proxy in
                List {
                    if let lines = session.lyrics?.lines {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            if !line.text.trimmingCharacters(in: .whitespaces).isEmpty {
                                Button { session.setNextTimingLine(index) } label: { row(line, index: index) }
                                    .listRowBackground(Color.clear)
                                    .id(index)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: session.timingNextLine) { _, next in
                    guard let next else { return }
                    withAnimation { proxy.scrollTo(next, anchor: .center) }
                }
                .onAppear { if let next = session.timingNextLine { proxy.scrollTo(next, anchor: .center) } }
            }
            HStack(spacing: 10) {
                Button("Undo") { session.undoTap() }
                    .buttonStyle(.bordered)
                    .disabled(session.timingTaps?.isEmpty ?? true)
                Button("No singing") { session.tapBeat() }
                    .buttonStyle(.bordered)
                Button {
                    session.tapLine()
                } label: {
                    Text("Now").font(.title3.weight(.bold)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.saffron)
            }
            .padding(.horizontal)
            HStack {
                Button("Cancel", role: .cancel) { session.cancelTiming() }
                Spacer()
                Text("\(session.timingTaps?.count ?? 0) taps").font(.caption).foregroundStyle(Theme.softInk)
                Spacer()
                Button("Done") { Task { onFinished(await session.finishTiming()) } }
                    .fontWeight(.semibold)
                    .disabled((session.timingTaps?.filter { !$0.isBeat }.count ?? 0) < 3)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private func row(_ line: LyricLine, index: Int) -> some View {
        let isNext = session.timingNextLine == index
        let timed = session.timingTaps?.contains { $0.lyricTime == line.start } ?? false
        return HStack(spacing: 8) {
            Image(systemName: isNext ? "arrowtriangle.right.fill" : timed ? "checkmark" : "circle")
                .font(.caption)
                .foregroundStyle(isNext ? Theme.saffron : Theme.softInk)
                .frame(width: 16)
            Text(line.transliteration ?? line.text)
                .font(isNext ? .body.weight(.semibold) : .body)
                .foregroundStyle(isNext ? Theme.ink : Theme.softInk)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}
