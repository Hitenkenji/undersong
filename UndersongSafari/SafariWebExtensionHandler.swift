import Foundation
import SafariServices
import UndersongCore

/// Native side of the Safari extension. The page overlay asks it for settings, karaoke
/// spellings (shared Swift rules, so they match the app), translations, and whether the
/// free tier allows a new song. Shares state with the app through the App Group.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
        Task {
            let reply = await handle(message)
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: reply]
            context.completeRequest(returningItems: [response], completionHandler: nil)
        }
    }

    private func handle(_ message: [String: Any]) async -> [String: Any] {
        let defaults = SharedStore.defaults
        switch message["action"] as? String {
        case "status":
            return [
                "isPro": SharedStore.isPro,
                "targetLanguage": defaults.string(forKey: SharedStore.Key.targetLanguage) ?? "en",
                "romanizationStyle": defaults.string(forKey: SharedStore.Key.romanizationStyle) ?? "casual",
                "communityLyrics": defaults.object(forKey: SharedStore.Key.communityLyrics) as? Bool ?? true,
            ]

        case "romanize":
            let lines = message["lines"] as? [String] ?? []
            let language = (message["language"] as? String).flatMap(SongLanguage.init(rawValue:))
            let style = (defaults.string(forKey: SharedStore.Key.romanizationStyle)).flatMap(RomanizationStyle.init(rawValue:)) ?? .casual
            return ["lines": lines.map { Transliterator.romanize($0, language: language, style: style).text },
                    "script": Script.detect(in: lines.prefix(8).joined(separator: " ")).rawValue]

        case "useSong":
            // Same free-tier rule as the app: one new song a day across app and Safari.
            let key = message["key"] as? String ?? ""
            let policy = UsagePolicy()
            var uses = (defaults.data(forKey: "songUses")).flatMap { try? JSONDecoder().decode([SongUse].self, from: $0) } ?? []
            let entitlement: Entitlement = SharedStore.isPro ? .pro(plan: .monthly, renewsAt: nil) : .free
            switch policy.decide(songKey: key, entitlement: entitlement, uses: uses, history: [], now: .now) {
            case .allowed:
                uses.append(SongUse(songKey: key, countedAt: .now))
                if let data = try? JSONEncoder().encode(uses) { defaults.set(data, forKey: "songUses") }
                return ["allowed": true]
            case .replay:
                return ["allowed": true]
            case .limitReached, .fairUseCap:
                return ["allowed": false]
            }

        case "translate":
            guard let base = (Bundle.main.object(forInfoDictionaryKey: "UndersongAPIBase") as? String).flatMap(URL.init(string:)),
                  let body = try? JSONSerialization.data(withJSONObject: message["request"] ?? [:]) else {
                return ["error": "Translation service isn't configured in this build."]
            }
            var request = URLRequest(url: base.appendingPathComponent("v1/translate"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            if let token = Bundle.main.object(forInfoDictionaryKey: "UndersongAPIToken") as? String, !token.isEmpty {
                request.setValue(token, forHTTPHeaderField: "X-Undersong-Token")
            }
            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["error": "Bad reply"]
            } catch {
                return ["error": error.localizedDescription]
            }

        case "titleHint":
            // The app picks this up (if it's listening) and shows the same song's lyrics.
            if let title = message["title"] as? String, !title.isEmpty { SharedStore.postTitleHint(String(title.prefix(300)), url: (message["url"] as? String).flatMap(URL.init(string:))) }
            return ["ok": true]

        default:
            return ["error": "Unknown action"]
        }
    }
}
