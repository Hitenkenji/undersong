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

    func testMostOfTheLinesWordsInOrderSnap() {
        let song = lyrics(["Ek baar hota hai phir na hoga ye dobara", "Hai mera dil churake le gaya", "Churane wala mera qaatil"])
        XCTAssertEqual(HeardLineMatcher.wordMatch("hota hai ek baat phir na hoga", in: [song], language: .hindi)?.lines.map(\.id), [0])
        XCTAssertNil(HeardLineMatcher.wordMatch("main nikla gaddi leke raste pe", in: [song], language: .hindi))
        XCTAssertNil(HeardLineMatcher.wordMatch("mera dil", in: [song], language: .hindi))
    }

    func testUnclearHeardLinesAreNotShown() {
        XCTAssertFalse(HeardLineMatcher.isClear("ول د", language: .hindi))
        XCTAssertFalse(HeardLineMatcher.isClear("جھال جھال کا باہو کھڑ جات جا vidéo ہے", language: .hindi))
        XCTAssertFalse(HeardLineMatcher.isClear("jhal jhal jhal jhal jhal", language: .hindi))
        XCTAssertFalse(HeardLineMatcher.isClear("I'll give you a special one tonight", language: .hindi, allowEnglish: false))
        XCTAssertTrue(HeardLineMatcher.isClear("I'll give you a special one tonight", language: .hindi))
        XCTAssertTrue(HeardLineMatcher.isClear("hai mera dil churake le gaya", language: .hindi, minimumWords: 4, allowEnglish: false))
        XCTAssertTrue(HeardLineMatcher.isClear("कैसी तन्हाई है मस्ती सी छाई है", language: .hindi, minimumWords: 4))
        XCTAssertTrue(HeardLineMatcher.isClear("kaisi tanhai hai masti si chhai hai", language: .hindi, minimumWords: 4))
    }
}
