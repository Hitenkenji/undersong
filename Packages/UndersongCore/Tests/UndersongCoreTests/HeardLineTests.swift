import XCTest
@testable import UndersongCore

final class HeardLineTests: XCTestCase {
    private func lyrics(_ lines: [String], language: SongLanguage = .hindi) -> Lyrics {
        Lyrics(lines: lines.enumerated().map { LyricLine(id: $0, start: Double($0) * 4, text: $1, source: .community) },
               language: language, source: .community)
    }

    func testMisheardLineSnapsToTheLyric() {
        let song = lyrics(["Tujhe dekha to ye jaana sanam", "Pyaar hota hai deewana sanam", "Ab yahan se kahan jaayen hum"])
        let match = HeardLineMatcher.match("tujhe dekha toh yeh jana sanam", in: [song], language: .hindi)
        XCTAssertEqual(match?.lines.map(\.id), [0])
    }

    func testHeardAcrossALineBreakCoversBothLines() {
        let song = lyrics(["Tujhe dekha to ye jaana sanam", "Pyaar hota hai deewana sanam", "Ab yahan se kahan jaayen hum"])
        let match = HeardLineMatcher.match("tujhe dekha to ye jana sanam pyar hota hai diwana sanam", in: [song], language: .hindi)
        XCTAssertEqual(match?.lines.map(\.id), [0, 1])
    }

    func testDifferentWordsDontSnap() {
        let song = lyrics(["Tujhe dekha to ye jaana sanam", "Pyaar hota hai deewana sanam"])
        XCTAssertNil(HeardLineMatcher.match("main nikla gaddi leke raste pe", in: [song], language: .hindi))
        XCTAssertNil(HeardLineMatcher.match("sanam", in: [song], language: .hindi))
    }
}
