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
                "communityLyrics": SharedStore.communityLyricsOn,
                "communityLyricsAvailable": SharedStore.communityLyricsAllowed,
            ]

        case "romanize":
            let lines = message["lines"] as? [String] ?? []
            let language = (message["language"] as? String).flatMap(SongLanguage.init(rawValue:))
            let style = (defaults.string(forKey: SharedStore.Key.romanizationStyle)).flatMap(RomanizationStyle.init(rawValue:)) ?? .casual
            return ["lines": lines.map { Transliterator.romanize($0, language: language, style: style).text },
                    "script": Script.detect(in: lines.prefix(8).joined(separator: " ")).rawValue]

        case "useSong":
            // Same free-tier rule as the app: the day's free songs are shared by app and Safari.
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
            guard let base = (Bundle.main.object(forInfoDictionaryKey: "UndersongAPIBase") as? String).flatMap(URL.init(string:)) else {
                return ["error": "Translation service isn't configured in this build."]
            }
            return await translate(message["request"] as? [String: Any] ?? [:], base: base)

        case "titleHint":
            // The app picks this up (if it's listening) and shows the same song's lyrics.
            if let title = message["title"] as? String, !title.isEmpty { SharedStore.postTitleHint(String(title.prefix(300)), url: (message["url"] as? String).flatMap(URL.init(string:))) }
            return ["ok": true]

        default:
            return ["error": "Unknown action"]
        }
    }

    /// The API's translation, checked as the app checks it: a line in English letters for a
    /// language written in its own, or with a word in a stray script, asked for again on its
    /// own; then a stray word still there is left out (when it's one of a few), and English
    /// letters still there are written in the target's own (when the converter knows them).
    private func translate(_ body: [String: Any], base: URL) async -> [String: Any] {
        let reply = await post(body, base: base)
        guard let target = (body["target"] as? String).flatMap(SongLanguage.init(rawValue:)),
              let sources = body["lines"] as? [String],
              var lines = reply["lines"] as? [[String: Any]] else { return reply }
        let hadContext = (body["context"] as? [Any])?.isEmpty == false
        func sourceText(of line: [String: Any]) -> String? {
            (line["index"] as? Int).flatMap { sources.indices.contains($0) ? sources[$0] : nil }
        }
        func problem(_ line: [String: Any]) -> TranslationCheck.Problem? {
            guard let source = sourceText(of: line), let meaning = line["meaning"] as? String else { return nil }
            return TranslationCheck.problem(meaning: meaning, source: source, target: target, hadContext: hadContext)
        }
        let wrong = lines.indices.filter { problem(lines[$0]) != nil }
        guard !wrong.isEmpty else { return reply }
        var again = body
        again["context"] = nil
        again["lines"] = wrong.compactMap { sourceText(of: lines[$0]) }
        if let redone = await post(again, base: base)["lines"] as? [[String: Any]] {
            for line in redone {
                guard let k = line["index"] as? Int, wrong.indices.contains(k) else { continue }
                var fixed = line
                fixed["index"] = lines[wrong[k]]["index"]
                // Still too short, but less so: the more of the line, the better.
                let longer = ((fixed["meaning"] as? String)?.count ?? 0) > ((lines[wrong[k]]["meaning"] as? String)?.count ?? 0)
                if problem(fixed) == nil || (problem(fixed) == .tooShort && problem(lines[wrong[k]]) == .tooShort && longer) { lines[wrong[k]] = fixed }
            }
        }
        for at in lines.indices {
            guard let source = sourceText(of: lines[at]), let meaning = lines[at]["meaning"] as? String else { continue }
            switch problem(lines[at]) {
            case .strayScript:
                if let kept = TranslationCheck.withoutStrayWords(meaning, source: source, target: target) { lines[at]["meaning"] = kept }
            case .romanised:
                if let native = TranslationCheck.inTargetLetters(meaning, target: target) { lines[at]["meaning"] = native }
            default:
                break
            }
        }
        var out = reply
        out["lines"] = lines
        return out
    }

    private func post(_ body: [String: Any], base: URL) async -> [String: Any] {
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return ["error": "Bad request"] }
        var request = URLRequest(url: base.appendingPathComponent("v1/translate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        if let token = Bundle.main.object(forInfoDictionaryKey: "UndersongAPIToken") as? String, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-Undersong-Token")
        }
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["error": "Bad reply"]
        } catch {
            return ["error": error.localizedDescription]
        }
    }
}
