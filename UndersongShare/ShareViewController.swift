import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share to Undersong: share a YouTube video, a Spotify track or any page (or just text)
/// and Undersong looks up the lyrics from its title. Only the title is passed to the app.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(model: model,
                                                            open: { [weak self] in self?.openApp() },
                                                            done: { [weak self] in self?.finish() }))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await resolve() }
    }

    private func resolve() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var url: URL?
        var text: String?
        for provider in providers {
            if url == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL
            }
            if text == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String
            }
        }
        // Some apps share a URL as text.
        if url == nil, let text, let found = TitleResolver.firstURL(in: text) { url = found }

        var title: String?
        if let url { title = await TitleResolver.title(for: url) }
        if title == nil, let text {
            let stripped = TitleResolver.removingURLs(text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { title = stripped }
        }
        await MainActor.run {
            if let title {
                SharedStore.postTitleHint(title, url: url)
                model.state = .found(title)
            } else {
                model.state = .failed
            }
        }
    }

    private func openApp() {
        guard let url = URL(string: "undersong://lyrics") else { return finish() }
        // Extensions can't call UIApplication.open directly; reach it through the
        // responder chain and the Objective-C runtime instead.
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector), let method = current.method(for: selector) {
                typealias OpenURL = @convention(c) (AnyObject, Selector, URL, [String: Any], ((Bool) -> Void)?) -> Void
                unsafeBitCast(method, to: OpenURL.self)(current, selector, url, [:], nil)
                break
            }
            responder = current.next
        }
        finish()
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}

@MainActor final class ShareModel: ObservableObject {
    enum State: Equatable { case working, found(String), failed }
    @Published var state: State = .working
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    let open: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.orange)
            switch model.state {
            case .working:
                ProgressView("Reading the title…")
            case .found(let title):
                Text("Undersong will find the lyrics for").font(.subheadline).foregroundStyle(.secondary)
                Text(title).font(.headline).multilineTextAlignment(.center).lineLimit(3)
                Text("If Undersong is already listening, the lyrics appear in a moment. Otherwise open it.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Open Undersong", action: open).buttonStyle(.borderedProminent).tint(.orange)
                Button("Done", action: done)
            case .failed:
                Text("Couldn't read a song title from this.").font(.headline)
                Button("Close", action: done)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

enum TitleResolver {
    static func firstURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
    }

    static func removingURLs(_ text: String) -> String {
        text.replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
    }

    /// The song or video title for a link: oEmbed for YouTube and Spotify, otherwise the
    /// page's og:title or <title>.
    static func title(for url: URL) async -> String? {
        let host = url.host?.lowercased() ?? ""
        if host.contains("youtube.com") || host.contains("youtu.be") {
            return await oEmbed("https://www.youtube.com/oembed", url: url, topicArtist: true)
        }
        if host.contains("spotify.com") {
            return await oEmbed("https://open.spotify.com/oembed", url: url, topicArtist: false)
        }
        return await pageTitle(url)
    }

    private static func oEmbed(_ endpoint: String, url: URL, topicArtist: Bool) async -> String? {
        var components = URLComponents(string: endpoint)
        components?.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "format", value: "json")]
        guard let request = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return await pageTitle(url) }
        struct Body: Decodable { var title: String?; var author_name: String? }
        guard let body = try? JSONDecoder().decode(Body.self, from: data), let title = body.title else { return nil }
        // Auto-generated YouTube Music channels are named "Artist - Topic".
        if topicArtist, let author = body.author_name, author.hasSuffix(" - Topic") {
            return title + " | " + author.replacingOccurrences(of: " - Topic", with: "")
        }
        return title
    }

    private static func pageTitle(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        let html = String(decoding: data.prefix(300_000), as: UTF8.self)
        for pattern in [#"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)"#, #"<title[^>]*>([^<]+)</title>"#] {
            if let r = html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                let match = String(html[r])
                if let value = match.range(of: #"(?<=content=["'])[^"']+|(?<=>)[^<]+"#, options: .regularExpression) {
                    let title = String(match[value]).replacingOccurrences(of: "&amp;", with: "&")
                        .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
                    if !title.isEmpty { return title }
                }
            }
        }
        return nil
    }
}
