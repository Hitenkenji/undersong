import XCTest
@testable import UndersongCore

final class LRCLIBTests: XCTestCase {
    func record(_ id: Int, artist: String, duration: Double, synced: Bool) -> LRCLIBClient.Record {
        .init(id: id, trackName: "Song", artistName: artist, albumName: nil, duration: duration, instrumental: false,
              plainLyrics: "a", syncedLyrics: synced ? "[00:01.00]a" : nil)
    }

    func testPicksClosestDurationSyncedVersion() {
        let song = SongIdentity(title: "Song", artist: "Singer", duration: 200)
        let best = LRCLIBClient.bestMatch([
            record(1, artist: "Singer", duration: 260, synced: true),   // extended mix
            record(2, artist: "Singer", duration: 201, synced: true),
            record(3, artist: "Singer", duration: 200, synced: false),
        ], for: song)
        XCTAssertEqual(best?.id, 2)
    }

    func testTranslationReplyParsing() throws {
        let reply = """
        ```json
        {"lines":[{"index":0,"meaning":"You are my everything","transliteration":"tum hi ho"}]}
        ```
        """
        let lines = try TranslationPrompt.parse(reply)
        XCTAssertEqual(lines.first?.meaning, "You are my everything")
    }
}
