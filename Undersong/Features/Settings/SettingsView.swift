import StoreKit
import SwiftUI
import UndersongCore

struct SettingsView: View {
    @Environment(UserSettings.self) private var settings
    @Environment(SubscriptionStore.self) private var store
    @Environment(LyricsSession.self) private var session
    @State private var manageSubscriptions = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                // Frosted rows like the cards on every other screen, not iOS's near-black ones.
                Group {
                    Section("Languages") {
                        Picker("Translate into", selection: $settings.targetLanguage) {
                            ForEach(SongLanguage.allCases) { Text($0.displayName).tag($0) }
                        }
                        NavigationLink {
                            LanguageListEditor()
                        } label: {
                            LabeledContent("Music I listen to", value: settings.listeningLanguages.map(\.displayName).joined(separator: ", "))
                        }
                    }

                    Section {
                        Toggle("Original lyrics", isOn: $settings.showOriginal)
                        Toggle("Translation", isOn: $settings.showTranslation)
                        Toggle("Karaoke (sing-along spelling)", isOn: $settings.showKaraoke)
                        Picker("Spelling style", selection: $settings.romanizationStyle) {
                            Text("Casual (dil, mohabbat)").tag(RomanizationStyle.casual)
                            Text("Learner (with accents)").tag(RomanizationStyle.scholarly)
                        }
                        Toggle("Show each line a moment early", isOn: $settings.slowMode)
                        VStack(alignment: .leading) {
                            Text("Text size")
                            Slider(value: $settings.textScale, in: 0.8...1.5, step: 0.05) {
                                Text("Text size")
                            } minimumValueLabel: {
                                Image(systemName: "textformat.size.smaller")
                            } maximumValueLabel: {
                                Image(systemName: "textformat.size.larger")
                            }
                        }
                    } header: {
                        Text("Lyrics card")
                    } footer: {
                        Text("Showing lines early gives you time to read a line before it's sung.")
                    }

                    Section {
                        Picker("Shape", selection: $settings.pipLayout) {
                            ForEach(PiPLayout.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Picker("Look", selection: $settings.cardStyle) {
                            ForEach(CardStyle.allCases) { Text($0.title).tag($0) }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Color")
                                Spacer()
                                Text(settings.pipColor.title).foregroundStyle(.secondary)
                            }
                            PiPColorPicker(selection: $settings.pipColor)
                        }
                        VStack(alignment: .leading) {
                            Text("Background")
                            Slider(value: $settings.pipBackground, in: 0...1) {
                                Text("Background")
                            } minimumValueLabel: {
                                Text("Subtle").font(.caption)
                            } maximumValueLabel: {
                                Text("Bold").font(.caption)
                            }
                        }
                        VStack(alignment: .leading) {
                            Text("Text size")
                            Slider(value: $settings.pipTextScale, in: 0.8...1.6, step: 0.1) {
                                Text("Text size")
                            } minimumValueLabel: {
                                Image(systemName: "textformat.size.smaller")
                            } maximumValueLabel: {
                                Image(systemName: "textformat.size.larger")
                            }
                        }
                        Toggle("Lock Screen and Dynamic Island", isOn: $settings.liveActivityEnabled)
                    } header: {
                        Text("Floating window")
                    } footer: {
                        Text("Shows the lyrics over YouTube and other apps. Pinch it smaller or swipe it to the edge to tuck it away. In Safari, the UnderSong extension gives a see-through overlay instead.")
                    }

                    Section {
                        ForEach(settings.listeningLanguages.filter { DisplayScript.options(for: $0.script, language: $0).count > 1 }, id: \.self) { language in
                            Picker(language.displayName, selection: Binding(
                                get: { settings.displayScript(for: language) },
                                set: { settings.setDisplayScript($0, for: language) })) {
                                ForEach(DisplayScript.options(for: language.script, language: language)) { option in
                                    Text(option == .original ? "As written" : option.label).tag(option)
                                }
                            }
                        }
                    } header: {
                        Text("Show lyrics in")
                    } footer: {
                        Text("\"As written\" keeps each song's own alphabet. Or show Hindi songs in Urdu letters, Urdu songs in Hindi letters, and so on: the words stay the same, only the letters change. You can also switch from the lyrics card.")
                    }

                    if SharedStore.communityLyricsAllowed {
                        Section {
                            Toggle("Use community lyrics (LRCLIB)", isOn: $settings.useCommunityLyrics)
                        } header: {
                            Text("Lyrics sources")
                        } footer: {
                            Text("Test builds only. When on, your \(Device.name) looks up synced lyrics from LRCLIB, a free community database, for better accuracy and timing. UnderSong's servers never store lyrics. When off, UnderSong translates what it hears.")
                        }
                    }

                    Section {
                        Toggle("Share what works", isOn: $settings.shareWhatWorks)
                    } footer: {
                        Text("Once a video's lyrics are confirmed, UnderSong remembers the song, which copy of its lyrics fit, and how its timing lines up, so the next play is instant. When on, this is shared with anyone who plays the same video or song, and you get theirs. Only the video's title, the song's name and the timing are shared, never lyrics, audio or anything about you.")
                    }

                    Section {
                        NavigationLink {
                            CaptionsHowToScreen()
                        } label: {
                            Label("Turn on closed captions", systemImage: "captions.bubble")
                        }
                        Toggle("Remind me when a video has captions", isOn: Binding(get: { !settings.captionsTipOff },
                                                                                   set: { settings.captionsTipOff = !$0 }))
                        Toggle("Read Hindi, Urdu and other captions online", isOn: $settings.readCaptionsOnline)
                        Toggle("Start screen reading with Listen", isOn: $settings.startScreenReadingWithListen)
                    } header: {
                        Text("Captions")
                    } footer: {
                        Text("A video's own captions are the most accurate lyrics: the exact words as sung, in time. With screen reading on, UnderSong reads them and translates them. \(Device.name) can't read some scripts, such as Hindi's, so when it can't, a picture of just the caption strip goes to UnderSong's server to be read by Google's text reader. Pictures aren't kept.")
                    }

                    Section {
                        Toggle("Hear the words online", isOn: $settings.recogniseSingingOnline)
                    } footer: {
                        Text("Writes out the sung words far more clearly than your \(Device.name) can alone, and follows remixes and mashups. \(OnlineHearing.disclosure) Off: no clips leave your \(Device.name).")
                    }

                    Section("UnderSong Pro") {
                        LabeledContent("Plan", value: planLabel)
                        if store.entitlement.isPro {
                            Button("Manage subscription") { manageSubscriptions = true }
                        } else {
                            Button("See Pro plans") { session.showPaywall = true }
                        }
                        Button("Restore purchases") { Task { await store.restore() } }
                    }

                    Section("Privacy") {
                        Label("UnderSong doesn't record or keep what it hears.", systemImage: "lock.shield")
                        Label("Your library and translations stay on this device.", systemImage: "iphone")
                        Link("Privacy policy", destination: AppLinks.privacy)
                    }

                    Section {
                        Link(destination: AppLinks.support) { Label("Help and support", systemImage: "questionmark.circle") }
                        Link(destination: AppLinks.terms) { Label("Terms of use", systemImage: "doc.text") }
                    } footer: {
                        Text("Translations are made by AI and can be wrong, and words written out from the singing may not match the official lyrics.")
                    }

                    #if DEBUG
                    Section {
                        Toggle("Send test logs", isOn: Binding(
                            get: { TestLog.isOn },
                            set: { UserDefaults.standard.set(!$0, forKey: TestLog.offKey) }))
                    } header: {
                        Text("Test build")
                    } footer: {
                        Text("Sends what UnderSong decided on each play (the title it read, the lyrics it chose, how the timing went, your ratings) so problems can be fixed. No audio and no lyrics. Only in test builds, never in the App Store version.")
                    }
                    #endif

                    Section {
                        LabeledContent("Version", value: Self.version)
                    }
                }
                .listRowBackground(Rectangle().fill(.ultraThinMaterial))
            }
            .scrollContentBackground(.hidden)
            .readableWidth()
            .background(GlowBackground())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .manageSubscriptionsSheet(isPresented: $manageSubscriptions)
        }
    }

    /// "1.0 (2)": with the build, which testers report bugs against.
    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? ""
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return short }
        return "\(short) (\(build))"
    }

    private var planLabel: String {
        switch store.entitlement {
        case .free: "Free · \(UsagePolicy().freeSongsPerDay) songs a day"
        case .trial(let ends): "Trial until \(ends.formatted(date: .abbreviated, time: .shortened))"
        case .pro(let plan, _): plan == .yearly ? "Pro Yearly" : "Pro Monthly"
        }
    }
}

private struct LanguageListEditor: View {
    @Environment(UserSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        List {
            Section {
                ForEach(settings.listeningLanguages) { Text("\($0.displayName) · \($0.nativeName)") }
                    .onMove { settings.listeningLanguages.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { settings.listeningLanguages.remove(atOffsets: $0) }
            } footer: {
                Text("Drag to reorder. UnderSong tries the first language first when it listens.")
            }
            Section("Add") {
                ForEach(SongLanguage.allCases.filter { !settings.listeningLanguages.contains($0) }) { lang in
                    Button("\(lang.displayName) · \(lang.nativeName)") { settings.listeningLanguages.append(lang) }
                }
            }
        }
        .toolbar { EditButton() }
        .navigationTitle("Music I listen to")
    }
}

/// Swatches for the floating window's background colour.
struct PiPColorPicker: View {
    @Binding var selection: PiPColor

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(PiPColor.allCases) { color in
                    Button {
                        selection = color
                    } label: {
                        PiPColorSwatch(color: color, isSelected: selection == color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color.title)
                    .accessibilityAddTraits(selection == color ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// One swatch, split out so the compiler type-checks it quickly.
private struct PiPColorSwatch: View {
    let color: PiPColor
    let isSelected: Bool

    var body: some View {
        let lightEdge: Double = color.isLight ? 0 : 0.15
        let greyEdge: Double = color.isLight ? 0.4 : 0
        // Theme.accent is a gradient.
        let ring: AnyShapeStyle = isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.clear)
        return Circle().fill(color.fill).frame(width: 32, height: 32)
            .overlay(Circle().strokeBorder(Color.white.opacity(lightEdge), lineWidth: 1))
            .overlay(Circle().strokeBorder(Color.gray.opacity(greyEdge), lineWidth: 1))
            .overlay { sparkle }
            .padding(3)
            .overlay(Circle().strokeBorder(ring, lineWidth: 2.5))
    }

    @ViewBuilder private var sparkle: some View {
        if color == .look {
            Image(systemName: "sparkles").font(.caption.weight(.bold)).foregroundStyle(.white)
        }
    }
}
