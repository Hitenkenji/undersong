import XCTest
@testable import UndersongCore

final class MediaTitleTests: XCTestCase {
    func testYouTubeBollywoodTitle() {
        let r = MediaTitleParser.parse("Main Hoon Na - Full Song | Shah Rukh Khan | Sushmita Sen | Sonu Nigam 🎵 #bollywood")
        XCTAssertFalse(r.isMashup)
        XCTAssertEqual(r.candidates.first?.title, "Main Hoon Na")
        XCTAssertTrue(r.candidates.contains { $0.artist == "Sonu Nigam" || $0.artist == "Shah Rukh Khan" })
    }

    func testOfficialVideoNoise() {
        let r = MediaTitleParser.parse("Kesariya (Official Video) - Brahmastra | Arijit Singh")
        XCTAssertEqual(r.candidates.first?.title, "Kesariya")
    }

    func testArtistDashTitle() {
        let r = MediaTitleParser.parse("Arijit Singh - Tum Hi Ho (Lyrics)")
        XCTAssertTrue(r.candidates.contains(SongIdentity(title: "Tum Hi Ho", artist: "Arijit Singh")))
    }

    func testMashupSplitsSongs() {
        let r = MediaTitleParser.parse("Bollywood Mashup 2024 | Kesariya x Tum Hi Ho x Raataan Lambiyan | DJ Remix")
        XCTAssertTrue(r.isMashup)
        XCTAssertEqual(Array(r.mashupSongs.prefix(3)), ["Kesariya", "Tum Hi Ho", "Raataan Lambiyan"])
    }
}
