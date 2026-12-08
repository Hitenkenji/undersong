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

    func testQuotedSongAfterTheArtist() {
        let r = MediaTitleParser.parse("BTS (방탄소년단) 'Dynamite' Official MV")
        XCTAssertEqual(r.candidates.first, SongIdentity(title: "Dynamite", artist: "BTS"))
        let butter = MediaTitleParser.parse("BTS (방탄소년단) ‘Butter’ Official MV")
        XCTAssertEqual(butter.candidates.first?.title, "Butter")
        let lemon = MediaTitleParser.parse("米津玄師「Lemon」")
        XCTAssertEqual(lemon.candidates.first?.title, "Lemon")
        // An apostrophe inside a word is not a quote.
        XCTAssertEqual(MediaTitleParser.parse("Don't Stop Me Now - Queen").candidates.first?.title, "Don't Stop Me Now")
    }

    func testMashupSplitsSongs() {
        let r = MediaTitleParser.parse("Bollywood Mashup 2024 | Kesariya x Tum Hi Ho x Raataan Lambiyan | DJ Remix")
        XCTAssertTrue(r.isMashup)
        XCTAssertEqual(Array(r.mashupSongs.prefix(3)), ["Kesariya", "Tum Hi Ho", "Raataan Lambiyan"])
    }

    func testRemixCreditsInDescription() {
        let description = """
        Baazigar remix by Farooq Got Audio 🔥
        🎵 Original Song: Baazigar O Baazigar
        Singers: Kumar Sanu, Alka Yagnik
        Tracklist: none
        """
        let songs = MediaTitleParser.songsInDescription(description)
        XCTAssertEqual(songs.first, SongIdentity(title: "Baazigar O Baazigar", artist: "Kumar Sanu"))
        XCTAssertTrue(songs.contains(SongIdentity(title: "Baazigar O Baazigar", artist: "")))
        XCTAssertEqual(MediaTitleParser.parse("Baazigar (Farooq Got Remix)").candidates.first?.title, "Baazigar")
        XCTAssertEqual(LRCLIBClient.cleanTitle("Baazigar (DJ Remix)"), "Baazigar")
    }

    func testVersionLabel() {
        let title = "Baadshah O Baadshah (Farooq Got Audio Remix) | Baadshah | Hip Hop/Trap Mix"
        XCTAssertEqual(MediaTitleParser.versionLabel(title), "Farooq Got Audio Remix")
        XCTAssertTrue(MediaTitleParser.isRearranged("Farooq Got Audio Remix"))
        XCTAssertEqual(MediaTitleParser.versionLabel("Tum Hi Ho (Vocals Only)"), "Vocals Only")
        XCTAssertFalse(MediaTitleParser.isRearranged("Vocals Only"))
        XCTAssertNil(MediaTitleParser.versionLabel("Teri Meri (From \"Bodyguard\")"))
        XCTAssertNil(MediaTitleParser.versionLabel("Main Hoon Na - Full Song | Shah Rukh Khan"))
    }

    func testProducerTagIsARemix() {
        XCTAssertEqual(MediaTitleParser.versionLabel("Tumhe Jo Maine Dekha (FarooqGotAudio)"), "FarooqGotAudio")
        XCTAssertEqual(MediaTitleParser.versionLabel("Tumhe Jo Maine Dekha (FarooqGotAudio…"), "FarooqGotAudio")
        XCTAssertTrue(MediaTitleParser.isRearranged("FarooqGotAudio"))
        XCTAssertNil(MediaTitleParser.versionLabel("Tumhe Jo Maine Dekha (Main Hoon Na)"))
    }

    func testGenreTagsAreNotSongs() {
        let parsed = MediaTitleParser.parse("Hae Mera Dil X Dil Kehta Hai II Banger || Hip Hop || Trap")
        XCTAssertFalse(parsed.candidates.contains { $0.title == "Hip Hop" || $0.title == "Banger" || $0.title == "Trap" })
        XCTAssertFalse(MediaTitleParser.namesASong("Banger || Hip Hop || Trap"))
    }

    func testSpeedChangingUploads() {
        XCTAssertTrue(MediaTitleParser.changesSpeed("Tum Hi Ho (Slowed + Reverb)"))
        XCTAssertTrue(MediaTitleParser.changesSpeed("Kesariya - Sped Up"))
        XCTAssertTrue(MediaTitleParser.changesSpeed("Pasoori [Nightcore]"))
        XCTAssertFalse(MediaTitleParser.changesSpeed("Tum Hi Ho (Lyrics)"))
        XCTAssertFalse(MediaTitleParser.changesSpeed("Slow Motion Angreza"))
    }

    func testSeparatorMisreadAfterAQuote() {
        XCTAssertEqual(MediaTitleParser.parse("Haare Haare\" I Juh Beats Remix").candidates.first?.title, "Haare Haare")
    }

    func testTitleInHindiLettersFirstGoesByTheEnglishName() {
        let parsed = MediaTitleParser.parse("बाज़ीगर मैं बाज़ीगर, दिलवालों का मैं दिलबर | Baazigar O Baazigar - 4K | Shahrukh Khan, Kajol | Kumar Sanu")
        XCTAssertEqual(parsed.candidates.first?.title, "Baazigar O Baazigar")
        XCTAssertFalse(parsed.isMashup)
    }

    func testDashStuckToATag() {
        let parsed = MediaTitleParser.parse("Dil Ne Yeh Kaha Hain Dil Se -HD | Dhadkan | Sonu Nigam")
        XCTAssertEqual(parsed.candidates.first?.title, "Dil Ne Yeh Kaha Hain Dil Se")
        XCTAssertFalse(parsed.candidates.contains { $0.title.contains("HD") })
    }

    func testTwoSongsBlendedWithAnX() {
        let parsed = MediaTitleParser.parse("Hae Mera Dil X Dil Kehta Hai || Banger || Hip Hop || Trap || Remix DNa")
        XCTAssertEqual(parsed.mashupSongs, ["Hae Mera Dil", "Dil Kehta Hai"])
        // Two singers aren't two songs.
        XCTAssertFalse(MediaTitleParser.parse("Badshah x Aastha Gill - Kar Gayi Chull").isMashup)
    }

    func testBracketedSecondNameIsOptional() {
        let parsed = MediaTitleParser.parse("Haare Haare (Hum To Dil Se Haare) HD - Josh 2000 - Aishwarya Rai - Free")
        XCTAssertEqual(parsed.candidates.first?.title, "Haare Haare")
        XCTAssertTrue(parsed.candidates.contains { $0.title.hasPrefix("Haare Haare (Hum To Dil Se Haare") })
    }

    func testFilmAfterABarIsNotTheSong() {
        let parsed = MediaTitleParser.parse("Guzarish (Farooq Got Audio Remix) | Ghajini | Hip Hop/Trap Mix")
        XCTAssertEqual(parsed.candidates.first?.title, "Guzarish")
        XCTAssertFalse(parsed.candidates.contains { $0.title == "Ghajini" })
    }

    func testCutOffLastPartIsDropped() {
        let parsed = MediaTitleParser.parse("बाज़ीगर मैं बाज़ीगर, दिलवालों का मैं दिलबर । Baa...")
        XCTAssertFalse(parsed.candidates.contains { $0.title.hasPrefix("Baa") })
        XCTAssertEqual(parsed.candidates.first?.title, "बाज़ीगर मैं बाज़ीगर, दिलवालों का मैं दिलबर")
        // A one-part title cut short keeps what's there.
        XCTAssertEqual(MediaTitleParser.parse("Teri Meri Prem Kahani (Vocals Only )...").candidates.first?.title, "Teri Meri Prem Kahani")
    }

    func testWordsAfterANoiseBracketAreNotTheTitle() {
        XCTAssertEqual(MediaTitleParser.parse("Yaad Piya Ki Aane Lagi (Official Video) Falguni Pathak | Sunny Deol, Mahima C | Pyaar Koi Khel Nahin").candidates.first?.title,
                       "Yaad Piya Ki Aane Lagi")
        XCTAssertEqual(MediaTitleParser.parse("Aap Jaisa Koi (Music Video) Feroz Khan, Zeenat Aman | Nazia Hassan | Qurbani").candidates.first?.title,
                       "Aap Jaisa Koi")
        XCTAssertEqual(MediaTitleParser.parse("Jiya Jale Full Video Song 4k 60fps | Dil Se 1998").candidates.first?.title, "Jiya Jale")
    }

    func testGluedKaIsSplitAsAVariant() {
        XCTAssertTrue(LRCLIBClient.spellingVariants("Tumse Milke Dilka Jo Haal").contains("Tumse Milke Dil Ka Jo Haal"))
    }

    func testVersionNumberIsNotTheSongName() {
        let parsed = MediaTitleParser.parse("Hai Mera Dil 2.0 (FarooqGotAudio Remix) | Josh | Hip Hop/Trap Mix")
        XCTAssertEqual(parsed.candidates.first?.title, "Hai Mera Dil")
        XCTAssertEqual(MediaTitleParser.versionLabel("Hai Mera Dil 2.0 (FarooqGotAudio Remix) | Josh | Hip Hop/Trap Mix"), "FarooqGotAudio Remix")
    }

    func testTalksAreNotSongs() {
        XCTAssertTrue(MediaTitleParser.isTalk("Mufti Example Sahab | New Bayan 2026 | Emotional"))
        XCTAssertTrue(MediaTitleParser.isTalk("Full Islamic Lecture on Patience"))
        XCTAssertTrue(MediaTitleParser.isTalk("Jumma Khutbah - Example Masjid"))
        XCTAssertTrue(MediaTitleParser.isTalk("The Example Podcast #42"))
        XCTAssertTrue(MediaTitleParser.isTalk("صبر پر بیان"))
        XCTAssertFalse(MediaTitleParser.isTalk("Bayaan - Nahi Milta (Official Video)"))
        XCTAssertFalse(MediaTitleParser.isTalk("Speechless (Full Song)"))
        XCTAssertFalse(MediaTitleParser.isTalk("Tum Hi Ho - Aashiqui 2 | Arijit Singh"))
    }
}
