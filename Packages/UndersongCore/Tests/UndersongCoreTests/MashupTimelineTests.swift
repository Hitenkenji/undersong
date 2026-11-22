import XCTest
@testable import UndersongCore

final class MashupTimelineTests: XCTestCase {
    func testPlainDescription() throws {
        let text = """
        Old songs mashup 💕
        Songs:
        0:00 Tujhe Dekha To - DDLJ
        01:12 Ho Gaya Hai Tujhko To Pyar Sajna
        2:05 – Pyar Aaya | Kumar Sanu
        1:03:10 Are Re Are
        Subscribe for more!
        """
        let t = try XCTUnwrap(MashupTimeline.parse(text))
        XCTAssertEqual(t.entries.map(\.start), [0, 72, 125, 3790])
        XCTAssertEqual(t.entries[0].title, "Tujhe Dekha To - DDLJ")
        XCTAssertEqual(t.entries[0].candidates.first?.title, "Tujhe Dekha To")
        XCTAssertEqual(t.entries[2].candidates.first?.title, "Pyar Aaya")
        XCTAssertEqual(t.entry(at: 80)?.entry.title, "Ho Gaya Hai Tujhko To Pyar Sajna")
        XCTAssertNil(t.entry(at: -5))
    }

    func testTitleThenTime() throws {
        let text = """
        1. Humko Humise Chura Lo (1:27)
        2. Main Yahaan Hoon (2:15)
        3. Dil Pe Tera Ikhtiyaar - 2:52
        """
        let t = try XCTUnwrap(MashupTimeline.parse(text))
        XCTAssertEqual(t.entries.map(\.title), ["Humko Humise Chura Lo", "Main Yahaan Hoon", "Dil Pe Tera Ikhtiyaar"])
        XCTAssertEqual(t.entries.map(\.start), [87, 135, 172])
    }

    func testSummaryWithQuotedSongs() throws {
        let text = """
        •\t0:01 - 1:26: Starts with melodic romantic hits, including sections from "Ladki Nahin Hai Woh Jaadu Hai" and "Pehli Baar Dil Yun Bekaraar" (0:23).
        •\t1:27 - 2:08: Transitions into soulful ballads, featuring tracks like "Humko Humise Chura Lo" (1:27).
        •\t3:14 - 7:03: Includes songs such as "Aaja Maiya" (3:21) and "Are Re Are" (6:44).
        Yeh Jo Teri Payalon Ki Chhan Chhan" (10:38).
        """
        let t = try XCTUnwrap(MashupTimeline.parse(text))
        XCTAssertEqual(t.entries.map(\.title), ["Ladki Nahin Hai Woh Jaadu Hai", "Pehli Baar Dil Yun Bekaraar", "Humko Humise Chura Lo",
                                                 "Aaja Maiya", "Are Re Are", "Yeh Jo Teri Payalon Ki Chhan Chhan"])
        XCTAssertEqual(t.entries.map(\.start), [1, 23, 87, 201, 404, 638])
        XCTAssertEqual(t.entry(at: 1262)?.entry.title, "Yeh Jo Teri Payalon Ki Chhan Chhan")
    }

    func testNeedsTwoSongs() {
        XCTAssertNil(MashupTimeline.parse("Uploaded 3:45 ago"))
        XCTAssertNil(MashupTimeline.parse("No times here"))
    }

    func testChapters() throws {
        let t = try XCTUnwrap(MashupTimeline.fromChapters([("Intro", 0), ("Tujhe Dekha To", 12), ("Pyar Aaya", 95)]))
        XCTAssertEqual(t.entries.map(\.title), ["Tujhe Dekha To", "Pyar Aaya"])
    }
}
