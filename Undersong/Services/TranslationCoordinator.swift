import Foundation
import NaturalLanguage
import Observation
import SwiftUI
import Translation
import UndersongCore

/// Picks the best translator for a language pair:
/// 1. Apple's on-device Translation framework when it supports the pair (free, private).
/// 2. Undersong's cloud model otherwise (needed today for Urdu and Farsi, and for
///    idiom notes). The cloud service translates and forgets: it stores no lyric text.
@MainActor
@Observable
final class TranslationCoordinator {
    /// Drives the hidden `.translationTask` host. Apple only hands out sessions through views.
    var configuration: TranslationSession.Configuration?

    private struct Job {
        let lines: [String]
        let source: Locale.Language?
        let target: Locale.Language
        /// Only asks the listener to download the pair's languages (no lines).
        var prepare = false
        let continuation: CheckedContinuation<[String], Error>
    }
    private var pending: [Job] = []
    /// Wakes the session running for `configuration`, which stays open for the next lines
    /// (a new session for each line cost time on every caption).
    private var wake: AsyncStream<Void>.Continuation?
    private var sessionID: UUID?
    private let cloud = CloudTranslator()

    enum Route { case onDevice, cloud }

    /// Whether this build has Undersong's online translation service configured.
    var hasCloud: Bool { cloud.baseURL != nil }
    /// The engine that produced the last translation (for the source label).
    private(set) var lastEngine: TranslationEngine?
    /// Why better engines weren't used last time, for the source sheet.
    private(set) var skipped: [TranslationEngine: String] = [:]

    /// The lines came back in English when another language was asked for.
    /// Lines the online model answered in English letters (Urdu as "Unke liye…"), or as a
    /// paragraph that translated the context lines too, asked for again on their own. Urdu,
    /// Hindi or Punjabi still in English letters is then written in its own letters where
    /// the words are known spellings (see `TranslationCheck`).
    private func checked(_ lines: [TranslatedLine], for request: TranslationRequest) async -> [TranslatedLine] {
        let hadContext = request.context?.isEmpty == false
        func problem(_ line: TranslatedLine) -> TranslationCheck.Problem? {
            guard request.lines.indices.contains(line.index) else { return nil }
            if let found = TranslationCheck.problem(meaning: line.meaning, source: request.lines[line.index], target: request.target, hadContext: hadContext) {
                return found
            }
            if let earlier = request.earlier, earlier.indices.contains(line.index), let had = earlier[line.index],
               TranslationCheck.dropsEarlier(meaning: line.meaning, earlier: had) { return .dropsEarlier }
            return nil
        }
        var out = lines
        let wrong = out.indices.filter { problem(out[$0]) != nil }
        guard !wrong.isEmpty else { return out }
        let kinds = Set(wrong.compactMap { problem(out[$0])?.rawValue }).sorted().joined(separator: ", ")
        print("[Undersong] \(wrong.count)/\(out.count) online translations came back \(kinds): asking for them again on their own")
        var again = request
        again.context = nil
        again.earlier = nil
        again.lines = wrong.map { request.lines[out[$0].index] }
        if let reply = try? await cloud.translate(again) {
            for redo in reply.lines where again.lines.indices.contains(redo.index) {
                let at = wrong[redo.index]
                let original = out[at].index
                var fixed = redo
                fixed.index = original
                // Still too short, but less so: the more of the line, the better.
                let partial: Set<TranslationCheck.Problem?> = [.tooShort, .dropsEarlier]
                if problem(fixed) == nil || (partial.contains(problem(fixed)) && partial.contains(problem(out[at])) && fixed.meaning.count > out[at].meaning.count) {
                    out[at] = fixed
                }
            }
        }
        // Still too short, or still without its start: the line asked for a sentence (or half)
        // at a time, the meanings put together. Given "…would not focus on it. The Quran says:
        // \"Ma Rabbim…", the open model kept answering the quote alone.
        for at in out.indices where problem(out[at]) == .tooShort || problem(out[at]) == .dropsEarlier {
            let pieces = TranslationCheck.pieces(of: request.lines[out[at].index])
            guard pieces.count > 1 else {
                print("[Undersong] a line still too short can't be asked for in pieces")
                continue
            }
            var split = request
            split.context = nil
            split.earlier = nil
            split.lines = pieces
            guard let reply = try? await cloud.translate(split) else {
                print("[Undersong] a line still too short was asked for in \(pieces.count) pieces: no answer")
                continue
            }
            let parts = reply.lines.filter { pieces.indices.contains($0.index) }.sorted { $0.index < $1.index }
            guard parts.count == pieces.count else {
                print("[Undersong] a line still too short was asked for in \(pieces.count) pieces: \(parts.count) came back")
                continue
            }
            var fixed = out[at]
            fixed.meaning = parts.map(\.meaning).joined(separator: " ")
            let spellings = parts.compactMap(\.transliteration)
            if spellings.count == parts.count { fixed.transliteration = spellings.joined(separator: " ") }
            if problem(fixed) == nil || fixed.meaning.count > out[at].meaning.count {
                print("[Undersong] a line still too short was asked for in \(pieces.count) pieces")
                out[at] = fixed
            } else {
                print("[Undersong] a line still too short was asked for in \(pieces.count) pieces: no longer for it")
            }
        }
        var lettered = 0, left = 0
        // A word that slipped into another script, still: left out.
        for at in out.indices where problem(out[at]) == .strayScript {
            if let kept = TranslationCheck.withoutStrayWords(out[at].meaning, source: request.lines[out[at].index], target: request.target) {
                out[at].meaning = kept
            }
        }
        for at in out.indices where problem(out[at]) == .romanised {
            if let native = TranslationCheck.inTargetLetters(out[at].meaning, target: request.target) {
                out[at].meaning = native
                lettered += 1
            } else {
                left += 1
            }
        }
        let still = out.indices.filter { problem(out[$0]) != nil }.count
        print("[Undersong] after asking again: \(still) of \(wrong.count) still off\(lettered > 0 ? ", \(lettered) written in \(request.target.rawValue) letters" : "")\(left > 0 ? ", \(left) left in English letters" : "")")
        return out
    }

    static func answeredInEnglish(_ lines: [TranslatedLine], target: SongLanguage) -> Bool {
        guard target != .english else { return false }
        let text = lines.map(\.meaning).joined(separator: " ")
        guard text.count >= 20 else { return false }
        return NLLanguageRecognizer.dominantLanguage(for: text) == .english
    }

    func route(from source: SongLanguage?, to target: SongLanguage) async -> Route {
        guard let source else { return .cloud }
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: source.rawValue),
                                                         to: Locale.Language(identifier: target.rawValue))
        switch status {
        case .installed, .supported: return .onDevice
        default: return .cloud
        }
    }

    /// Translates a song's lines with the best translator available, all free except the
    /// optional online service:
    /// 1. Undersong's online service, when this build has one configured.
    /// 2. Apple Intelligence's on-device model (iPhone 15 Pro and newer): reads the song as
    ///    a whole, so it handles poetry and idioms far better than a phrase translator.
    /// 3. Apple's Translation framework, fed verse by verse so each line has context.
    func translate(_ request: TranslationRequest) async throws -> [TranslatedLine] {
        var skipped: [TranslationEngine: String] = [:]
        defer { self.skipped = skipped }
        if hasCloud {
            do {
                var reply = try await cloud.translate(request)
                // The open model slips back into English now and then, most often given the
                // lines before as context: asked once more with the lines alone.
                if Self.answeredInEnglish(reply.lines, target: request.target), request.context?.isEmpty == false {
                    var alone = request
                    alone.context = nil
                    print("[Undersong] the online translation came back in English: asking again without the lines before")
                    if let again = try? await cloud.translate(alone) { reply = again }
                }
                if Self.answeredInEnglish(reply.lines, target: request.target) {
                    // An open model slipping back into English (Spanish asked for, English
                    // back): translated on the phone instead.
                    print("[Undersong] the online translation came back in English, not \(request.target.rawValue): translating on the phone instead")
                    skipped[.freeAI] = "Answered in English, not \(request.target.displayName)"
                } else if !reply.lines.isEmpty {
                    lastEngine = reply.engine == "anthropic" ? .claude : .freeAI
                    #if DEBUG
                    print("[Undersong] online translation answered by \(reply.engine ?? "an unnamed engine")")
                    #endif
                    return await checked(reply.lines, for: request)
                } else {
                    skipped[.freeAI] = "Gave no lines"
                }
            } catch {
                skipped[.freeAI] = error.localizedDescription
            }
        } else {
            skipped[.claude] = "Not set up"
            skipped[.freeAI] = "Not set up yet"
        }
        if var lines = await AppleIntelligenceTranslator.translate(request), !lines.isEmpty {
            lastEngine = .appleIntelligence
            print("[Undersong] translated \(lines.count)/\(request.lines.count) lines with Apple Intelligence")
            // Fill any line the model skipped with Apple's translator.
            let done = Set(lines.map(\.index))
            let missing = request.lines.indices.filter { !done.contains($0) && !request.lines[$0].isEmpty }
            if !missing.isEmpty {
                var rest = request
                rest.lines = missing.map { request.lines[$0] }
                if let filled = try? await translateWithAppleTranslation(rest) {
                    lines += filled.map { TranslatedLine(index: missing[$0.index], meaning: $0.meaning) }
                }
            }
            return lines
        }
        skipped[.appleIntelligence] = "Not available on this \(Device.name)"
        skipped[.youtubeCaptions] = "Used when screen reading sees English captions"
        let lines = try await translateWithAppleTranslation(request)
        lastEngine = .appleTranslate
        return lines
    }

    private func translateWithAppleTranslation(_ original: TranslationRequest) async throws -> [TranslatedLine] {
        var request = original
        // Apple's translator knows Hindi in Devanagari, not Urdu, Punjabi or romanised Hindi.
        // They're one spoken language: rewrite the lines in Devanagari and translate them as
        // Hindi. Needed whenever the online service fails too (its daily quota, no network),
        // not only when it isn't set up.
        let script = Script.detect(in: request.lines.prefix(12).joined(separator: " "))
        if let lang = request.source, lang.isHindustani, lang != .hindi || script != .devanagari {
            request.lines = ScriptConverter.devanagariForTranslation(request.lines, from: script)
            request.source = .hindi
        }
        let route = await route(from: request.source, to: request.target)
        print("[Undersong] translation route \(request.source?.rawValue ?? "?") → \(request.target.rawValue): \(route)")
        if route == .onDevice {
            do {
                let out = try await onDevice(request.lines,
                                             source: request.source.map { Locale.Language(identifier: $0.rawValue) },
                                             target: Locale.Language(identifier: request.target.rawValue))
                return out.enumerated().map { TranslatedLine(index: $0.offset, meaning: $0.element) }
            } catch {
                print("[Undersong] on-device translation failed: \(error)")
                throw error
            }
        }
        throw CloudTranslator.Failure.notConfigured
    }

    private func onDevice(_ lines: [String], source: Locale.Language?, target: Locale.Language, prepare: Bool = false) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            pending.append(Job(lines: lines, source: source, target: target, prepare: prepare, continuation: continuation))
            if configuration?.source == source && configuration?.target == target {
                // The session for this pair is open: it takes the lines at once.
                if let wake { wake.yield() } else { configuration?.invalidate() }
            } else {
                // The open session is another pair's: it ends, and this pair's opens.
                wake?.finish()
                wake = nil
                sessionID = nil
                configuration = TranslationSession.Configuration(source: source, target: target)
            }
        }
    }

    /// Called by `TranslationHost` with a live session for the current configuration. It
    /// stays open, translating each job as it comes, until the configuration changes.
    func run(_ session: TranslationSession) async {
        // The pair this session is for (the configuration may change while it runs).
        let pair = (source: configuration?.source, target: configuration?.target)
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        wake?.finish()
        wake = continuation
        sessionID = id
        defer {
            if sessionID == id { wake = nil; sessionID = nil }
            continuation.finish()
        }
        continuation.yield()
        for await _ in stream {
            while !Task.isCancelled,
                  let index = pending.firstIndex(where: { $0.source == pair.source && $0.target == pair.target }) {
                let job = pending.remove(at: index)
                do {
                    if job.prepare {
                        try await session.prepareTranslation()
                        job.continuation.resume(returning: [])
                    } else {
                        job.continuation.resume(returning: try await Self.translateInVerses(job.lines, session: session))
                    }
                } catch {
                    job.continuation.resume(throwing: error)
                }
            }
            if Task.isCancelled || configuration?.source != pair.source || configuration?.target != pair.target { break }
            // Lines for another pair waited behind these: that pair's session next.
            if let next = pending.first {
                wake = nil
                sessionID = nil
                configuration = TranslationSession.Configuration(source: next.source, target: next.target)
                break
            }
        }
    }

    // MARK: Instant

    /// Pairs whose languages are on the phone, checked now and then (a download finishes).
    private var installedPairs: [String: (ok: Bool, at: Date)] = [:]
    private var offeredDownload: Set<String> = []

    /// The lines translated on the phone at once: Apple's translator, only for a pair whose
    /// languages are already downloaded. Never goes online and never waits on the listener
    /// (nil when it can't, the first time asking once to download the pair).
    func quick(_ original: [String], source: SongLanguage?, target: SongLanguage) async -> [String]? {
        var lines = original
        var spoken = source
        // As for the full translation: Urdu, Punjabi and romanised Hindi go as Hindi.
        let script = Script.detect(in: lines.joined(separator: " "))
        if let lang = spoken, lang.isHindustani, lang != .hindi || script != .devanagari {
            lines = ScriptConverter.devanagariForTranslation(lines, from: script)
            spoken = .hindi
        }
        guard let language = spoken, language != target,
              !lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        let from = Locale.Language(identifier: language.rawValue), to = Locale.Language(identifier: target.rawValue)
        let key = language.rawValue + ">" + target.rawValue
        if installedPairs[key].map({ $0.ok || Date().timeIntervalSince($0.at) < 30 }) != true {
            let status = await LanguageAvailability().status(from: from, to: to)
            installedPairs[key] = (status == .installed, Date())
            print("[Undersong] instant translation \(key): \(status == .installed ? "on the phone" : status == .supported ? "not downloaded" : "not offered")")
            if status == .supported { offerDownload(key, from: from, to: to) }
        }
        guard installedPairs[key]?.ok == true else { return nil }
        do {
            return try await onDevice(lines, source: from, target: to)
        } catch {
            print("[Undersong] instant translation failed: \(error)")
            return nil
        }
    }

    /// Asks once for the pair's languages (Apple's own sheet), so translations come at once
    /// from then on. Not in test runs.
    private func offerDownload(_ key: String, from: Locale.Language, to: Locale.Language) {
        let asked = "translationDownloadOffered." + key
        guard !offeredDownload.contains(key), !UserDefaults.standard.bool(forKey: asked),
              !ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("UNDERSONG_") }) else { return }
        offeredDownload.insert(key)
        UserDefaults.standard.set(true, forKey: asked)
        print("[Undersong] instant translation: asking to download \(key)")
        Task {
            _ = try? await onDevice([], source: from, target: to, prepare: true)
            installedPairs[key] = nil
        }
    }
}

extension TranslationCoordinator {
    /// Sends a few lines at a time as one text, so the translator sees each line in the
    /// context of its verse, then splits the result back into lines. If the line breaks
    /// don't survive, that verse is translated line by line instead.
    static func translateInVerses(_ lines: [String], session: TranslationSession) async throws -> [String] {
        var verses: [[Int]] = []
        var current: [Int] = []
        for (i, line) in lines.enumerated() {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank || current.count == 4 {
                if !current.isEmpty { verses.append(current) }
                current = []
            }
            if !blank { current.append(i) }
        }
        if !current.isEmpty { verses.append(current) }

        var out = Array(repeating: "", count: lines.count)
        let requests = verses.enumerated().map { v, indices in
            TranslationSession.Request(sourceText: indices.map { lines[$0] }.joined(separator: "\n"), clientIdentifier: String(v))
        }
        var leftovers: [Int] = []
        for r in try await session.translations(from: requests) {
            guard let id = r.clientIdentifier, let v = Int(id), v < verses.count else { continue }
            let parts = r.targetText.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if parts.count == verses[v].count {
                for (k, i) in verses[v].enumerated() { out[i] = parts[k] }
            } else {
                leftovers += verses[v]
            }
        }
        if !leftovers.isEmpty {
            let single = leftovers.map { TranslationSession.Request(sourceText: lines[$0], clientIdentifier: String($0)) }
            for r in try await session.translations(from: single) {
                if let id = r.clientIdentifier, let i = Int(id), i < out.count { out[i] = r.targetText }
            }
        }
        return out
    }
}

/// Invisible view that owns the Translation session.
struct TranslationHost: View {
    @Bindable var coordinator: TranslationCoordinator

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .translationTask(coordinator.configuration) { session in
                await coordinator.run(session)
            }
    }
}

/// Calls Undersong's translation API (see /backend). Set `UNDERSONG_API_BASE` in project.yml.
struct CloudTranslator {
    enum Failure: LocalizedError {
        case notConfigured, server(Int)
        var errorDescription: String? {
            switch self {
            case .notConfigured: "Translation for this language needs \(AppBrand.name)'s online service, which isn't set up in this build yet."
            case .server(let code): "Translation service error (\(code))."
            }
        }
    }

    var baseURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "UndersongAPIBase") as? String)
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    struct Reply: Decodable {
        var lines: [TranslatedLine]
        /// "anthropic" or "workers-ai".
        var engine: String?
    }

    func translate(_ request: TranslationRequest) async throws -> Reply {
        guard let baseURL else { throw Failure.notConfigured }
        var urlRequest = URLRequest(url: baseURL.appendingPathComponent("v1/translate"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = Bundle.main.object(forInfoDictionaryKey: "UndersongAPIToken") as? String, !token.isEmpty {
            urlRequest.setValue(token, forHTTPHeaderField: "X-Undersong-Token")
        }
        urlRequest.timeoutInterval = 30
        // The earlier meanings are for checking the answer here, not for the server.
        var body = request
        body.earlier = nil
        urlRequest.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.server(status) }
        return try JSONDecoder().decode(Reply.self, from: data)
    }
}
