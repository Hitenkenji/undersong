import Foundation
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
        let continuation: CheckedContinuation<[String], Error>
    }
    private var pending: [Job] = []
    private let cloud = CloudTranslator()

    enum Route { case onDevice, cloud }

    /// Whether this build has Undersong's online translation service configured.
    var hasCloud: Bool { cloud.baseURL != nil }

    func route(from source: SongLanguage?, to target: SongLanguage) async -> Route {
        guard let source else { return .cloud }
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: source.rawValue),
                                                         to: Locale.Language(identifier: target.rawValue))
        switch status {
        case .installed, .supported: return .onDevice
        default: return .cloud
        }
    }

    /// Translates a song's lines. Falls back from on-device to cloud if the former fails.
    func translate(_ request: TranslationRequest) async throws -> [TranslatedLine] {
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
                if !hasCloud { throw error }
            }
        }
        return try await cloud.translate(request)
    }

    private func onDevice(_ lines: [String], source: Locale.Language?, target: Locale.Language) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            pending.append(Job(lines: lines, source: source, target: target, continuation: continuation))
            if configuration?.source == source && configuration?.target == target {
                configuration?.invalidate()
            } else {
                configuration = TranslationSession.Configuration(source: source, target: target)
            }
        }
    }

    /// Called by `TranslationHost` with a live session for the current configuration.
    func run(_ session: TranslationSession) async {
        while let index = pending.firstIndex(where: { $0.source == configuration?.source && $0.target == configuration?.target }) {
            let job = pending.remove(at: index)
            do {
                let requests = job.lines.enumerated().map {
                    TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
                }
                let responses = try await session.translations(from: requests)
                var out = Array(repeating: "", count: job.lines.count)
                for r in responses {
                    if let id = r.clientIdentifier, let i = Int(id), i < out.count { out[i] = r.targetText }
                }
                job.continuation.resume(returning: out)
            } catch {
                job.continuation.resume(throwing: error)
            }
        }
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
            case .notConfigured: "Translation for this language needs Undersong's online service, which isn't set up in this build yet."
            case .server(let code): "Translation service error (\(code))."
            }
        }
    }

    var baseURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "UndersongAPIBase") as? String)
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    func translate(_ request: TranslationRequest) async throws -> [TranslatedLine] {
        guard let baseURL else { throw Failure.notConfigured }
        var urlRequest = URLRequest(url: baseURL.appendingPathComponent("v1/translate"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = Bundle.main.object(forInfoDictionaryKey: "UndersongAPIToken") as? String, !token.isEmpty {
            urlRequest.setValue(token, forHTTPHeaderField: "X-Undersong-Token")
        }
        urlRequest.timeoutInterval = 30
        urlRequest.httpBody = try JSONEncoder().encode(request)
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.server(status) }
        struct Envelope: Decodable { var lines: [TranslatedLine] }
        return try JSONDecoder().decode(Envelope.self, from: data).lines
    }
}
