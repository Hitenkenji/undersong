import XCTest
@testable import UndersongCore

final class LRCLIBTests: XCTestCase {
    static let verse = (1...8).map { "line \($0)" }.joined(separator: "\n")
    static let syncedVerse = (1...8).map { "[00:\(String(format: "%02d", $0 * 4)).00]line \($0)" }.joined(separator: "\n")

    func record(_ id: Int, artist: String, duration: Double, synced: Bool) -> LRCLIBClient.Record {
        .init(id: id, trackName: "Song", artistName: artist, albumName: nil, duration: duration, instrumental: false,
              plainLyrics: Self.verse, syncedLyrics: synced ? Self.syncedVerse : nil)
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
                                instrumental: false, plainLyrics: LRCLIBTests.verse, syncedLyrics: LRCLIBTests.syncedVerse)
        }
        let song = SongIdentity(title: "Main Hoon Na", artist: "")
        XCTAssertNil(LRCLIBClient.bestMatch([rec("Hustlin'"), rec("Chak Dum Dum")], for: song))
        XCTAssertEqual(LRCLIBClient.bestMatch([rec("Hustlin'"), rec("Main Hoon Na (From \"Main Hoon Na\")")], for: song)?.trackName,
                       "Main Hoon Na (From \"Main Hoon Na\")")
    }

    func testOddSpellingsFindTheSongOnPartOfTheTitle() {
        func rec(_ title: String) -> LRCLIBClient.Record {
            LRCLIBClient.Record(id: 1, trackName: title, artistName: "Someone", albumName: nil, duration: nil,
                                instrumental: false, plainLyrics: LRCLIBTests.verse, syncedLyrics: LRCLIBTests.syncedVerse)
        }
        XCTAssertEqual(LRCLIBClient.cleanTitle("Tumse Milke Dilka Jo Haal [Full Song]"), "Tumse Milke Dilka Jo Haal")
        XCTAssertEqual(LRCLIBClient.partialQueries(title: "Tumse Milke Dilka Jo Haal", artist: ""),
                       ["Tumse Milke Dilka", "Tumse Milke", "Dilka Jo Haal"])
        XCTAssertTrue(LRCLIBClient.partialQueries(title: "Tum Hi Ho", artist: "Arijit Singh").contains("Tum Hi Arijit Singh"))
        XCTAssertTrue(LRCLIBClient.partialQueries(title: "Kesariya", artist: "").isEmpty)
        // "Dilka" and Shazam's "Haj" still find "Dil Ka Jo Haal"; a song that only shares
        // the first words doesn't.
        let odd = SongIdentity(title: "Tumse Milke Dilka Jo Haal", artist: "")
        let typo = SongIdentity(title: "Tumse Milke Dil Ka Haj Jo Haal", artist: "")
        let records = [rec("Tumse Milke"), rec("Tumse Milke Dil Ka Jo Haal")]
        XCTAssertEqual(LRCLIBClient.bestMatch(records, for: odd, strict: true)?.trackName, "Tumse Milke Dil Ka Jo Haal")
        XCTAssertEqual(LRCLIBClient.bestMatch(records, for: typo, strict: true)?.trackName, "Tumse Milke Dil Ka Jo Haal")
        XCTAssertNil(LRCLIBClient.bestMatch([rec("Tumse Milke")], for: odd, strict: true))
    }

    func testEnglishTranslationIsNotTheLyrics() {
        func rec(_ title: String, _ lines: [String]) -> LRCLIBClient.Record {
            let synced = lines.enumerated().map { "[00:\(String(format: "%02d", $0.offset * 4)).00]\($0.element)" }.joined(separator: "\n")
            return LRCLIBClient.Record(id: 1, trackName: title, artistName: "Abhijeet", albumName: nil, duration: nil,
                                       instrumental: false, plainLyrics: nil, syncedLyrics: synced)
        }
        let english = rec("Chori Chori Sapno Mein", [
            "Someone comes in my dreams secretly", "Someone keeps me awake at night", "My heart has been stolen by you",
            "I can't sleep without you", "Tell me who you are, my beloved", "Every night you come into my dreams",
        ])
        let romanised = rec("Chori Chori Sapno Mein", [
            "Chori chori sapno mein koi aata hai", "Raaton ko mujhe jagata hai", "Dil mera tune chura liya",
            "Tere bina neend nahi aati", "Kaun hai tu mujhe bata de", "Har raat tu sapno mein aata hai",
        ])
        XCTAssertTrue(LRCLIBClient.isTranslatedCopy(english))
        XCTAssertFalse(LRCLIBClient.isTranslatedCopy(romanised))
        XCTAssertThrowsError(try LRCLIBClient.lyrics(from: english))
        XCTAssertEqual(LRCLIBClient.bestMatch([english, romanised], for: SongIdentity(title: "Chori Chori Sapno Mein", artist: ""))?.syncedLyrics,
                       romanised.syncedLyrics)
        // English songs keep their English lyrics, whatever the title.
        XCTAssertFalse(LRCLIBClient.isTranslatedCopy(rec("Main Street", english.syncedLyrics!.components(separatedBy: "\n"))))
        XCTAssertFalse(LRCLIBClient.isTranslatedCopy(rec("Do It", english.syncedLyrics!.components(separatedBy: "\n"))))
        // The translation under each line is dropped, the song's own lines kept.
        let mixed = rec("Chori Chori Sapno Mein", zip(romanised.syncedLyrics!.components(separatedBy: "\n").map { String($0.dropFirst(10)) },
                                                       english.syncedLyrics!.components(separatedBy: "\n").map { String($0.dropFirst(10)) })
                                                   .flatMap { [$0, $1] })
        let kept = try? LRCLIBClient.lyrics(from: mixed)
        XCTAssertEqual(kept?.lines.filter { !$0.text.isEmpty }.count, 6)
        XCTAssertEqual(kept?.lines.first?.text, "Chori chori sapno mein koi aata hai")
    }

    func testFirstInOrderWaitsForEarlierJobs() async {
        let jobs: [@Sendable () async -> String?] = [
            { try? await Task.sleep(nanoseconds: 80_000_000); return nil },
            { try? await Task.sleep(nanoseconds: 40_000_000); return "second" },
            { "third" },
        ]
        let first = await Concurrent.firstInOrder(jobs)
        XCTAssertEqual(first, "second")
        let none: [@Sendable () async -> String?] = [{ nil }, { nil }]
        let empty = await Concurrent.firstInOrder(none)
        XCTAssertNil(empty)
    }
}

final class LRCLIBCopyChoiceTests: XCTestCase {
    func rec(_ id: Int, _ duration: Double, lines: Int = 8) -> LRCLIBClient.Record {
        let synced = (0..<lines).map { "[00:\(String(format: "%02d", $0 * 4)).00]baadshah o baadshah \($0)" }.joined(separator: "\n")
        return .init(id: id, trackName: "Baadshah O Baadshah", artistName: "Abhijeet", albumName: nil, duration: duration,
                     instrumental: false, plainLyrics: nil, syncedLyrics: synced)
    }

    func testCopyNearTheVideosLengthBeatsAFilmCut() {
        let song = SongIdentity(title: "Baadshah O Baadshah", artist: "", duration: 267)
        var unsynced = rec(2, 266)
        unsynced.syncedLyrics = nil
        unsynced.plainLyrics = (0..<8).map { "baadshah o baadshah \($0)" }.joined(separator: "\n")
        XCTAssertEqual(LRCLIBClient.bestMatch([rec(1, 400), unsynced], for: song)?.id, 2)
    }

    func testTwoLinesAreNotTheSong() {
        let song = SongIdentity(title: "Baadshah O Baadshah", artist: "")
        XCTAssertNil(LRCLIBClient.bestMatch([rec(1, 418, lines: 2)], for: song))
        XCTAssertEqual(LRCLIBClient.bestMatch([rec(1, 418, lines: 2), rec(2, 300)], for: song)?.id, 2)
    }

    func testARemixGetsATimedCopyOverAnUntimedOne() {
        // No length to go by: the timed copy, even in English letters, beats an untimed one
        // in Hindi letters, so the lyrics can follow the video.
        let remix = SongIdentity(title: "Baadshah O Baadshah", artist: "")
        var untimed = rec(2, 300)
        untimed.syncedLyrics = nil
        untimed.plainLyrics = (0..<8).map { "बादशाह ओ बादशाह \($0)" }.joined(separator: "\n")
        XCTAssertEqual(LRCLIBClient.bestMatch([untimed, rec(1, 400)], for: remix)?.id, 1)
    }
}
