import AppIntents
import ActivityKit
import SwiftUI
import WidgetKit

@main
struct UndersongWidgetsBundle: WidgetBundle {
    var body: some Widget {
        LyricsLiveActivity()
        LastSongWidget()
        StartListeningControl()
    }
}

/// Control Center and Lock Screen button: one tap starts listening.
struct StartListeningControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.undersong.app.start") {
            ControlWidgetButton(action: StartListeningIntent()) {
                Label("UnderSong", systemImage: "waveform")
            }
        }
        .displayName("Start UnderSong")
        .description("Start listening for the song that's playing.")
    }
}

private let saffron = Color(red: 1.00, green: 0.66, blue: 0.24)
private let rose = Color(red: 0.95, green: 0.36, blue: 0.52)
private let midnight = Color(red: 0.07, green: 0.06, blue: 0.16)
private let accent = LinearGradient(colors: [saffron, rose], startPoint: .leading, endPoint: .trailing)

/// Current line on the Lock Screen and in the Dynamic Island.
struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            LyricsActivityView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "waveform").foregroundStyle(accent).font(.title3)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.songTitle).font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        Text(context.state.line).font(.headline).lineLimit(1)
                        if let tr = context.state.translation {
                            Text(tr).font(.subheadline).foregroundStyle(saffron).lineLimit(1)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(accent)
            } compactTrailing: {
                Text(context.state.translation ?? context.state.line).font(.caption2).lineLimit(1).frame(maxWidth: 80)
            } minimal: {
                Image(systemName: "waveform").foregroundStyle(accent)
            }
            .keylineTint(rose)
        }
        // The small layout is the one CarPlay's dashboard (iOS 26 and later) and Apple
        // Watch show: the line being sung and its meaning, large enough to glance at.
        .supplementalActivityFamilies([.small])
    }
}

private struct LyricsActivityView: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    @Environment(\.activityFamily) private var family

    var body: some View {
        switch family {
        case .small:
            VStack(alignment: .leading, spacing: 4) {
                Text(context.state.line).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                    .environment(\.layoutDirection, context.state.isRightToLeft ? .rightToLeft : .leftToRight)
                if let tr = context.state.translation {
                    Text(tr).font(.subheadline).foregroundStyle(saffron).lineLimit(2).minimumScaleFactor(0.8)
                } else if let t = context.state.transliteration, t != context.state.line {
                    Text(t).font(.subheadline).foregroundStyle(saffron).lineLimit(1)
                }
            }
            .padding(10)
            .activityBackgroundTint(midnight.opacity(0.85))
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "waveform").foregroundStyle(accent)
                    Text(context.attributes.songTitle).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(context.attributes.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(context.state.line).font(.headline).lineLimit(2)
                    .environment(\.layoutDirection, context.state.isRightToLeft ? .rightToLeft : .leftToRight)
                if let t = context.state.transliteration, t != context.state.line {
                    Text(t).font(.subheadline).foregroundStyle(saffron).lineLimit(1)
                }
                if let tr = context.state.translation {
                    Text(tr).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                }
            }
            .padding(16)
            .activityBackgroundTint(midnight.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        }
    }
}

/// Home and Lock Screen widget: the last line you heard and its meaning.
struct LastSongWidget: Widget {
    struct Entry: TimelineEntry {
        let date: Date
        let title: String
        let line: String
        let translation: String?
    }

    struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> Entry {
            Entry(date: .now, title: "UnderSong", line: "دل نے کہا اب لوٹ آ", translation: "My heart said: come back now")
        }
        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(current()) }
        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            completion(Timeline(entries: [current()], policy: .after(.now.addingTimeInterval(1800))))
        }
        private func current() -> Entry {
            let d = SharedStore.defaults
            return Entry(date: .now,
                         title: d.string(forKey: SharedStore.Key.lastSongTitle) ?? "UnderSong",
                         line: d.string(forKey: SharedStore.Key.lastLine) ?? "Tap to translate a song",
                         translation: d.string(forKey: SharedStore.Key.lastTranslation))
        }
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LastSong", provider: Provider()) { entry in
            VStack(alignment: .leading, spacing: 6) {
                Label(entry.title, systemImage: "waveform").font(.caption.weight(.semibold)).foregroundStyle(saffron).lineLimit(1)
                Text(entry.line).font(.headline).foregroundStyle(.white).lineLimit(3)
                if let tr = entry.translation { Text(tr).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(2) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) {
                LinearGradient(colors: [midnight, Color(red: 0.24, green: 0.16, blue: 0.40)], startPoint: .top, endPoint: .bottom)
            }
        }
        .configurationDisplayName("Last song")
        .description("The last line UnderSong translated.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}
