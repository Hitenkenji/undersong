import XCTest
@testable import UndersongCore

final class DescriptionLyricsTests: XCTestCase {
    // Made-up verses in the shape of a lyrical upload's description.
    let sample = """
    Presenting the lyrical video of a song from the film.
    Singer: Some Singer
    Music Director - Some Composer
    Lyrics: Some Writer

    Lyrics:
    Chanda ki raat hai, dil mera saath hai
    Tere bina sajna, kaisi yeh baat hai
    Chanda ki raat hai, dil mera saath hai
    Tere bina sajna, kaisi yeh baat hai

    Aaja re aaja, mere dil ke paas aaja
    Sapno mein aake, tu yaad dila ja
    Aaja re aaja, mere dil ke paas aaja
    Sapno mein aake, tu yaad dila ja

    Subscribe for more: https://youtube.com/example
    #lyrics #hindisongs #90s
    """

    func testFindsTheVersesUnderTheCredits() throws {
        let lyrics = try XCTUnwrap(DescriptionLyrics.extract(sample))
        let sung = lyrics.lines.filter { !$0.text.isEmpty }.map(\.text)
        XCTAssertEqual(sung.count, 8)
        XCTAssertEqual(sung.first, "Chanda ki raat hai, dil mera saath hai")
        XCTAssertFalse(sung.contains { $0.contains("Singer") || $0.contains("Subscribe") })
    }

    func testSongListsAndCreditsAreNotLyrics() {
        let list = (1...12).map { "\($0). Some Song Name - Some Singer" }.joined(separator: "\n")
        XCTAssertNil(DescriptionLyrics.extract(list))
        let mashup = "Pehli Baar Dil: 00:22 - 01:05\nHumko Humise: 01:26 - 01:56\nMain Yahan Hoon: 02:09 - 02:30"
        XCTAssertNil(DescriptionLyrics.extract(mashup))
        XCTAssertNil(DescriptionLyrics.extract("Short description.\nSinger: Someone"))
    }

    func testDescriptionWithoutLyricsKeepsTheRest() {
        let kept = DescriptionLyrics.withoutLyrics(sample)
        XCTAssertTrue(kept.removed)
        XCTAssertTrue(kept.text.contains("Singer: Some Singer"))
        XCTAssertFalse(kept.text.contains("Chanda ki raat"))
    }

    // A talk's description: a share line, then search tags one per line (made-up names).
    func testSearchTagsAreNotLyrics() {
        let talk = """
        Please share this video with your friends and family so they can benefit too
        Jazakallah khair for watching till the end of this bayan

        Your Queries:
        mufti example sahab new bayan
        mufti example sahab latest bayan
        mufti example sahab bayan 2026
        mufti example sahab emotional bayan
        mufti example sahab full bayan
        mufti example sahab short bayan
        mufti example sahab islamic bayan
        mufti example sahab heart touching bayan
        mufti example sahab bayan in urdu
        mufti example sahab bayan in hindi
        """
        XCTAssertNil(DescriptionLyrics.extract(talk))
        // The same tags without a heading: most lines start alike, none repeats whole.
        let tags = talk.components(separatedBy: "Your Queries:\n")[1]
        XCTAssertNil(DescriptionLyrics.extract(tags))
        // A song above the tags is still found.
        let song = sample.components(separatedBy: "Subscribe")[0] + "\nTags:\n" + tags
        XCTAssertEqual(DescriptionLyrics.extract(song)?.lines.filter { !$0.text.isEmpty }.count, 8)
    }
}
