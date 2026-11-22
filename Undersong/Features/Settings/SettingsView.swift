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
                    Toggle("Slow mode: show lines early", isOn: $settings.slowMode)
                    VStack(alignment: .leading) {
                        Text("Text size")
                        Slider(value: $settings.textScale, in: 0.8...1.5, step: 0.05)
                    }
                } header: {
                    Text("Lyrics card")
                }

                Section {
                    Picker("Floating window look", selection: $settings.cardStyle) {
                        ForEach(CardStyle.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Lock Screen and Dynamic Island", isOn: $settings.liveActivityEnabled)
                } header: {
                    Text("Floating window")
                } footer: {
                    Text("On iPhone the floating window uses Picture in Picture, which Apple doesn't allow to be see-through, so choose a look instead. In Safari, the Undersong extension gives you a fully adjustable, transparent overlay.")
                }

                Section {
                    Toggle("Use community lyrics (LRCLIB)", isOn: $settings.useCommunityLyrics)
                } header: {
                    Text("Lyrics sources")
                } footer: {
                    Text("When on, your iPhone looks up synced lyrics from LRCLIB, a free community database, for better accuracy and timing. Undersong's servers never store lyrics. When off, Undersong translates what it hears.")
                }

                Section("Undersong Pro") {
                    LabeledContent("Plan", value: planLabel)
                    if store.entitlement.isPro {
                        Button("Manage subscription") { manageSubscriptions = true }
                    } else {
                        Button("See Pro plans") { session.showPaywall = true }
                    }
                    Button("Restore purchases") { Task { await store.restore() } }
                }

                Section("Privacy") {
                    Label("Audio is processed on this iPhone and never stored.", systemImage: "lock.shield")
                    Label("Your library and translations stay on this device.", systemImage: "iphone")
                    Link("Privacy policy", destination: URL(string: "https://undersong.app/privacy")!)
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .scrollContentBackground(.hidden)
            .background(GlowBackground())
            .navigationTitle("Settings")
            .manageSubscriptionsSheet(isPresented: $manageSubscriptions)
        }
    }

    private var planLabel: String {
        switch store.entitlement {
        case .free: "Free · 1 song a day"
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
                Text("Drag to reorder. Undersong tries the first language first when it listens.")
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
