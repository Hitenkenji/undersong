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

final class LRCLIBTitleTests: XCTestCase {
    func testCleansRecognitionTitles() {
        XCTAssertEqual(LRCLIBClient.cleanTitle(#"Teri Meri (From "Bodyguard")"#), "Teri Meri")
        XCTAssertEqual(LRCLIBClient.cleanTitle("Kesariya - From \"Brahmastra\""), "Kesariya")
        XCTAssertEqual(LRCLIBClient.cleanTitle("Pasoori (feat. Shae Gill)"), "Pasoori")
        XCTAssertEqual(LRCLIBClient.cleanTitle("Tum Hi Ho (Vocals Only)"), "Tum Hi Ho")
        XCTAssertEqual(LRCLIBClient.cleanTitle("Tum Hi Ho"), "Tum Hi Ho")
        XCTAssertEqual(LRCLIBClient.cleanTitle("KalHoNaaHo"), "Kal Ho Naa Ho")
        XCTAssertEqual(LRCLIBClient.mainArtist("Rahat Fateh Ali Khan & Shreya Ghoshal"), "Rahat Fateh Ali Khan")
    }
}

final class LyricsVariantTests: XCTestCase {
    func testFilmNameAndVariants() {
        XCTAssertEqual(LRCLIBClient.filmName(#"Teri Meri (From "Bodyguard")"#), "Bodyguard")
        XCTAssertNil(LRCLIBClient.filmName("Tum Hi Ho"))
        XCTAssertTrue(LRCLIBClient.spellingVariants("Kal Ho Naa Ho").contains("Kal Ho Na Ho"))
    }

    func testRejectsUnrelatedTitles() {
        func rec(_ title: String) -> LRCLIBClient.Record {
            LRCLIBClient.Record(id: 1, trackName: title, artistName: "Someone", albumName: nil, duration: nil,
                                instrumental: false, plainLyrics: "la", syncedLyrics: "[00:01.00]la")
        }
        let song = SongIdentity(title: "Main Hoon Na", artist: "")
        XCTAssertNil(LRCLIBClient.bestMatch([rec("Hustlin'"), rec("Chak Dum Dum")], for: song))
        XCTAssertEqual(LRCLIBClient.bestMatch([rec("Hustlin'"), rec("Main Hoon Na (From \"Main Hoon Na\")")], for: song)?.trackName,
                       "Main Hoon Na (From \"Main Hoon Na\")")
    }
}
