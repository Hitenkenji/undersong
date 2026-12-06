import XCTest
@testable import UndersongCore

/// Shan's test videos, title first: what the app would show for each, and how fast.
/// Runs only with UNDERSONG_EVAL_FILE set to a JSON list of
/// {"pair": 1, "kind": "original"|"remix", "id": "…", "title": "…", "length": 213, "description": "…"}
/// (the video's own title, length and description, as /v1/video returns them). Needs the
/// network (LRCLIB). Prints one line per video and a summary; never fails the build.
final class TitleEvalTests: XCTestCase {
    struct Video: Decodable {
        var pair: Int
        var kind: String
        var id: String
        var title: String
        var length: Double?
        var description: String?
        /// The song it really is ("Dil Dooba"), when known.
        var expect: String?
    }

    func testTitleFirstOnShansVideos() async throws {
        guard let path = ProcessInfo.processInfo.environment["UNDERSONG_EVAL_FILE"] else {
            throw XCTSkip("Set UNDERSONG_EVAL_FILE to run the title evaluation")
        }
        let videos = try JSONDecoder().decode([Video].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let finder = LyricsFinder()
        var chosen: [String: String] = [:]
        for v in videos {
            let started = Date()
            let parsed = MediaTitleParser.parse(v.title)
            var found: (SongIdentity, LyricsFinder.Found)?
            var how = "title"
            if let label = MediaTitleParser.versionLabel(v.title), MediaTitleParser.isRearranged(label),
               let base = parsed.candidates.first?.title,
               let version = await finder.findVersion(of: base, label: label, length: v.length) {
                found = version
                how = "version's own"
            }
            if found == nil {
                var guesses = parsed.candidates
                if let length = v.length, MediaTitleParser.versionLabel(v.title).map(MediaTitleParser.isRearranged) != true,
                   !MediaTitleParser.changesSpeed(v.title) {
                    guesses = guesses.map { var g = $0; if g.duration == nil { g.duration = length }; return g }
                }
                found = await finder.find(candidates: guesses)
                if found.map({ $0.1.lyrics.lines.filter { !$0.text.isEmpty }.count < 4 }) ?? true, let description = v.description {
                    var fresh = MediaTitleParser.songsInDescription(description) + parsed.candidates
                    if let length = v.length, MediaTitleParser.versionLabel(v.title).map(MediaTitleParser.isRearranged) != true,
                       !MediaTitleParser.changesSpeed(v.title) {
                        fresh = fresh.map { var g = $0; if g.duration == nil { g.duration = length }; return g }
                    }
                    fresh = fresh.filter { !guesses.contains($0) }
                    if !fresh.isEmpty, let more = await finder.find(candidates: Array(fresh.prefix(8))) {
                        found = more
                        how = "description"
                    }
                }
            }
            let seconds = Date().timeIntervalSince(started)
            let guesses = parsed.candidates.prefix(3).map(\.title).joined(separator: " / ")
            guard let (identity, hit) = found else {
                if let expect = v.expect { print("EVAL \(v.pair) \(v.kind) MISSING (expected \(expect))") }
                print("EVAL \(v.pair) \(v.kind) \(v.id): NO LYRICS in \(String(format: "%.1f", seconds)) s · title \"\(v.title.prefix(140))\" · guesses [\(guesses)]")
                continue
            }
            let l = hit.lyrics
            chosen["\(v.pair) \(v.kind)"] = TextNormalizer.normalize(LRCLIBClient.cleanTitle(identity.title))
            if let expect = v.expect {
                let a = TextNormalizer.normalize(LRCLIBClient.cleanTitle(identity.title)).replacingOccurrences(of: " ", with: "")
                let b = TextNormalizer.normalize(expect).replacingOccurrences(of: " ", with: "")
                let right = a.contains(b) || b.contains(a) && a.count >= 4 || TextNormalizer.similarity(a, b) >= 0.75
                print("EVAL \(v.pair) \(v.kind) \(right ? "RIGHT" : "WRONG") (expected \(expect))")
            }
            let lengthNote = l.duration.map { d in v.length.map { "copy \(Int(d)) s vs video \(Int($0)) s" } ?? "copy \(Int(d)) s" } ?? "copy length ?"
            print("EVAL \(v.pair) \(v.kind) \(v.id): \(identity.title) / \(identity.artist) via \(hit.sourceName) (\(how)) in \(String(format: "%.1f", seconds)) s · record \(l.recordID.map(String.init) ?? "-") by \(l.recordArtist ?? "-") · \(l.lines.filter { !$0.text.isEmpty }.count) lines, \(l.script), \(l.isSynced ? "synced" : "plain") · \(lengthNote) · title \"\(v.title.prefix(140))\" · guesses [\(guesses)]")
        }
        let right = videos.filter { v in v.expect != nil }.count
        print("EVAL videos with an expected song: \(right)")
        for pair in Set(videos.map(\.pair)).sorted() {
            let a = chosen["\(pair) original"], b = chosen["\(pair) remix"]
            let same = a != nil && b != nil && (a!.contains(b!) || b!.contains(a!) || TextNormalizer.similarity(a!, b!) >= 0.7)
            print("EVAL pair \(pair): original → \(a ?? "none"), remix → \(b ?? "none"): \(same ? "SAME SONG" : "DIFFERENT")")
        }
    }
}
