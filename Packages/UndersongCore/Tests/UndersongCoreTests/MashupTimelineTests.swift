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

    func testNumberedList() throws {
        let text = """
        Pehli Baar Dil Yun Bekaraar (0:23)
        2.  Humko Humise Chura Lo (1:27)
        9.  Yeh Jo Teri Payalon Ki Chhan Chhan (10:38)
        14. Dil Ne Yeh Kaha Hai Dil Se (21:58)
        17. Sajan Teri Dulhan (27:08)
        """
        let t = try XCTUnwrap(MashupTimeline.parse(text))
        XCTAssertEqual(t.entries.map(\.title), ["Pehli Baar Dil Yun Bekaraar", "Humko Humise Chura Lo", "Yeh Jo Teri Payalon Ki Chhan Chhan",
                                                 "Dil Ne Yeh Kaha Hai Dil Se", "Sajan Teri Dulhan"])
        XCTAssertEqual(t.entry(at: 1263)?.entry.title, "Yeh Jo Teri Payalon Ki Chhan Chhan")
    }

    func testBracketsHoursAndFilms() throws {
        let text = """
        Tracklist:
        [00:00] Kesariya – Brahmastra
        [3:45] Tum Hi Ho - Aashiqui 2
        [1:02:03] Raataan Lambiyan – Shershaah
        """
        let t = try XCTUnwrap(MashupTimeline.parse(text))
        XCTAssertEqual(t.entries.map(\.start), [0, 225, 3723])
        XCTAssertEqual(t.entries.map { $0.candidates.first?.title }, ["Kesariya", "Tum Hi Ho", "Raataan Lambiyan"])
    }

    func testUntimedSongList() {
        let text = """
        90s love mashup 💕 by SAM
        Songs used:
        1. Tujhe Dekha To
        2. Pyar Aaya – Kumar Sanu
        3) Kuch Kuch Hota Hai
        Follow on Instagram https://instagram.com/x
        """
        XCTAssertEqual(MashupTimeline.songList(in: text), ["Tujhe Dekha To", "Pyar Aaya – Kumar Sanu", "Kuch Kuch Hota Hai"])
        XCTAssertEqual(MashupTimeline.songList(in: "Songs: Tum Hi Ho, Kesariya, Raataan Lambiyan"), ["Tum Hi Ho", "Kesariya", "Raataan Lambiyan"])
        XCTAssertEqual(MashupTimeline.songList(in: "Like and subscribe"), [])
    }

    func testNeedsTwoSongs() {
        XCTAssertNil(MashupTimeline.parse("Uploaded 3:45 ago"))
        XCTAssertNil(MashupTimeline.parse("No times here"))
    }

    func testChapters() throws {
        let t = try XCTUnwrap(MashupTimeline.fromChapters([("Intro", 0), ("Tujhe Dekha To", 12), ("Pyar Aaya", 95)]))
        XCTAssertEqual(t.entries.map(\.title), ["Tujhe Dekha To", "Pyar Aaya"])
    }

    func testSongsWithTheirPartsOfTheVideo() {
        let plain = """
        * Pehli Baar Dil Yun Beqarar Hua Hai: (00:22 - 01:05), (06:44 - 07:06), (14:28 - 14:51)
        * Humko Humise Chura Lo: (01:26 - 01:56), (14:51 - 15:13)
        * Koi Ladki Hai: (18:15 - 18:35)
        """
        let timeline = MashupTimeline.parse(plain)
        XCTAssertEqual(timeline?.entries.count, 6)
        XCTAssertEqual(timeline?.entries.first, MashupTimeline.Entry(start: 22, end: 65, title: "Pehli Baar Dil Yun Beqarar Hua Hai"))
        XCTAssertEqual(timeline?.entry(at: 90)?.entry.title, "Humko Humise Chura Lo")
        XCTAssertEqual(timeline?.entry(at: 410)?.entry.title, "Pehli Baar Dil Yun Beqarar Hua Hai")
        XCTAssertEqual(timeline?.entry(at: 880)?.entry.title, "Pehli Baar Dil Yun Beqarar Hua Hai")
        XCTAssertEqual(timeline?.entry(at: 895)?.entry.title, "Humko Humise Chura Lo")
        XCTAssertEqual(timeline?.entry(at: 1100)?.entry.title, "Koi Ladki Hai")

        let linked = """
        * Main Yahan Hoon: ([02:09](https://www.youtube.com/watch?t=129s) - [02:30](https://www.youtube.com/watch?t=150s)), ([16:45](https://www.youtube.com/watch?t=1005s) - [17:09](https://www.youtube.com/watch?t=1029s))
        * Har Dil Jo Pyar Karega: ([31:07](https://www.youtube.com/watch?t=1867s) - [31:25](https://www.youtube.com/watch?t=1885s))
        """
        let fromLinks = MashupTimeline.parse(linked)
        XCTAssertEqual(fromLinks?.entries.map(\.title), ["Main Yahan Hoon", "Main Yahan Hoon", "Har Dil Jo Pyar Karega"])
        XCTAssertEqual(fromLinks?.entries.map(\.start), [129, 1005, 1867])
        XCTAssertEqual(fromLinks?.entries.last?.end, 1885)
    }
}
