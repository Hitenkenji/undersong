import XCTest
@testable import UndersongCore

final class ScreenTextTests: XCTestCase {
    typealias Item = ScreenTextInterpreter.Item

    let youtube: [Item] = [
        Item(text: "Main Hoon Na - Full Song | Shah Rukh Khan", x: 0.04, y: 0.36, w: 0.9, h: 0.028),
        Item(text: "Sushmita Sen | Sonu Nigam", x: 0.04, y: 0.39, w: 0.5, h: 0.028),
        Item(text: "12M views 15y ago", x: 0.04, y: 0.43, w: 0.4, h: 0.016),
        Item(text: "T-Series", x: 0.16, y: 0.47, w: 0.2, h: 0.018),
        Item(text: "Subscribe", x: 0.7, y: 0.47, w: 0.2, h: 0.018),
    ]

    func testTitleNeedsTwoReadingsAndWraps() {
        var reader = ScreenTextInterpreter()
        XCTAssertNil(reader.read(youtube).title)
        XCTAssertEqual(reader.read(youtube).title, "Main Hoon Na - Full Song | Shah Rukh Khan Sushmita Sen | Sonu Nigam")
    }

    func testCaptionsAreNewLinesAndOwnTextIsIgnored() {
        var reader = ScreenTextInterpreter()
        _ = reader.read(youtube)
        let caption = Item(text: "tum hi ho ab tum hi ho", x: 0.2, y: 0.25, w: 0.6, h: 0.02)
        let pip = Item(text: "zindagi ab tum hi ho", x: 0.5, y: 0.8, w: 0.4, h: 0.02)
        let r = reader.read(youtube + [caption, pip], ignoring: ["zindagi ab tum hi ho", "You are my life now"])
        XCTAssertEqual(r.newLines, ["tum hi ho ab tum hi ho"])
        XCTAssertEqual(r.captions, ["tum hi ho ab tum hi ho"])
        // Still on screen next time: not new any more.
        XCTAssertEqual(reader.read(youtube + [caption]).newLines, [])
    }

    func testAdsAreIgnored() {
        var reader = ScreenTextInterpreter()
        let ad: [Item] = [
            Item(text: "Get 50% off your first order today", x: 0.04, y: 0.36, w: 0.9, h: 0.03),
            Item(text: "Ad · 0:15", x: 0.04, y: 0.3, w: 0.2, h: 0.015),
            Item(text: "Skip ad", x: 0.75, y: 0.3, w: 0.2, h: 0.02),
        ]
        XCTAssertTrue(reader.read(ad).isAd)
        let r = reader.read(ad)
        XCTAssertTrue(r.isAd)
        XCTAssertNil(r.title)
        XCTAssertEqual(r.newLines, [])
        XCTAssertFalse(reader.read(youtube).isAd)
        // A sponsored card under the player isn't an ad playing.
        let card = [Item(text: "Sponsored", x: 0.04, y: 0.7, w: 0.2, h: 0.015)]
        XCTAssertFalse(reader.read(card).isAd)
        // A bare "Ad" banner, even near the player, isn't an ad playing.
        XCTAssertFalse(reader.read([Item(text: "Ad", x: 0.04, y: 0.3, w: 0.05, h: 0.015)]).isAd)
        XCTAssertTrue(ScreenTextInterpreter.isPlayingAdMarker("Sponsored · 1 of 2 · 0:15"))
        XCTAssertTrue(ScreenTextInterpreter.isAdMarker("Sponsored"))
        XCTAssertTrue(ScreenTextInterpreter.isAdMarker("Ad 1 of 2"))
        XCTAssertFalse(ScreenTextInterpreter.isAdMarker("Adhoore Khwab"))
        XCTAssertFalse(ScreenTextInterpreter.isAdMarker("Advertisement song lyrics video"))
    }

    func testPlayerTime() {
        XCTAssertEqual(ScreenTextInterpreter.playerTime(in: "1:23 / 4:56"), 83)
        XCTAssertEqual(ScreenTextInterpreter.playerTime(in: "1:02:03 / 1:30:00"), 3723)
        XCTAssertNil(ScreenTextInterpreter.playerTime(in: "1:23"))
        XCTAssertEqual(ScreenTextInterpreter.playerDuration(in: "1:23 / 4:56"), 296)
        XCTAssertNil(ScreenTextInterpreter.playerDuration(in: "4:56"))
    }

    func testCommentsAreNotCaptions() {
        var reader = ScreenTextInterpreter()
        _ = reader.read(youtube)
        let comment = Item(text: "this song brings back so many memories", x: 0.1, y: 0.7, w: 0.8, h: 0.018)
        let r = reader.read(youtube + [comment])
        XCTAssertEqual(r.newLines, ["this song brings back so many memories"])
        XCTAssertEqual(r.captions, [])
    }

    func testEnglishCaptionDetection() {
        XCTAssertTrue(ScreenTextInterpreter.looksEnglish("I am here for you, don't be afraid"))
        XCTAssertFalse(ScreenTextInterpreter.looksEnglish("main hoon na tere saath"))
    }
}
