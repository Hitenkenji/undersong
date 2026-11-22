import XCTest
@testable import UndersongCore

final class ScriptConverterTests: XCTestCase {
    func testHindiLineInUrduScript() {
        let r = ScriptConverter.convert("तुम ही हो, मेरी आशिक़ी", from: .devanagari, to: .urdu)
        XCTAssertEqual(r.text, "تم ہی ہو، میری عاشقی")
        XCTAssertEqual(r.certainty, 1)
    }

    func testUnknownHindiWordUsesLetterRules() {
        // "kitaab" isn't in the table: spelled by rules, no short vowels.
        let r = ScriptConverter.convert("किताब", from: .devanagari, to: .urdu)
        XCTAssertEqual(r.text, "کتاب")
        XCTAssertLessThan(r.certainty, 1)
    }

    func testUrduLineInDevanagari() {
        let r = ScriptConverter.convert("دل میں تیری یاد ہے", from: .nastaliq, to: .devanagari)
        XCTAssertTrue(r.text.hasPrefix("दिल"))
        XCTAssertTrue(r.text.hasSuffix("तेरी याद है"))
    }

    func testRomanToDevanagariRules() {
        XCTAssertEqual(RomanToDevanagari.convert("mohabbat"), "मोहब्बत")
        XCTAssertEqual(RomanToDevanagari.convert("kitaab"), "किताब")
        XCTAssertEqual(RomanToDevanagari.convert("baatein"), "बातें")
    }

    func testGurmukhiRoundTrip() {
        let g = ScriptConverter.convert("दिल तेरा", from: .devanagari, to: .gurmukhi).text
        XCTAssertEqual(g, "ਦਿਲ ਤੇਰਾ")
        XCTAssertEqual(ScriptConverter.convert(g, from: .gurmukhi, to: .devanagari).text, "दिल तेरा")
    }

    func testLineKeepsWordTimings() {
        let line = LyricLine(id: 0, start: 10, text: "दिल तेरा", words: [LyricWord(text: "दिल", start: 10), LyricWord(text: "तेरा", start: 11)], source: .community)
        let out = ScriptConverter.convert(line, from: .devanagari, to: .urdu)
        XCTAssertEqual(out.words.map(\.text), ["دل", "تیرا"])
        XCTAssertEqual(out.words.map(\.start), [10, 11])
    }

    func testOptions() {
        XCTAssertEqual(DisplayScript.options(for: .devanagari), [.original, .urdu, .gurmukhi, .roman])
        XCTAssertEqual(DisplayScript.options(for: .latin), [.original])
    }
}
