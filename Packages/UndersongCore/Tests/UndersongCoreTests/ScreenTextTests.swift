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

    func testTitleAboveTheInfoLineIsReadAtOnceAndWraps() {
        var reader = ScreenTextInterpreter()
        XCTAssertEqual(reader.read(youtube).title, "Main Hoon Na - Full Song | Shah Rukh Khan Sushmita Sen | Sonu Nigam")
        // Without the info line under it, a title needs two readings.
        var other = ScreenTextInterpreter()
        let bare = Array(youtube.prefix(2)) + [Item(text: "Like", x: 0.1, y: 0.7, w: 0.1, h: 0.014),
                                               Item(text: "Share", x: 0.4, y: 0.7, w: 0.1, h: 0.014),
                                               Item(text: "Download", x: 0.7, y: 0.7, w: 0.1, h: 0.014)]
        XCTAssertNil(other.read(bare).title)
        XCTAssertEqual(other.read(bare).title, "Main Hoon Na - Full Song | Shah Rukh Khan Sushmita Sen | Sonu Nigam")
    }

    func testCommentsAreNotTheTitle() {
        var reader = ScreenTextInterpreter()
        // A big comment under the video's info lines isn't its title.
        let comment = Item(text: "This song takes me back to my childhood every time", x: 0.04, y: 0.55, w: 0.9, h: 0.04)
        _ = reader.read(youtube + [comment])
        XCTAssertEqual(reader.read(youtube + [comment]).title, "Main Hoon Na - Full Song | Shah Rukh Khan Sushmita Sen | Sonu Nigam")
        // The comments sheet covers the title: its comments aren't titles either.
        var sheet = ScreenTextInterpreter()
        let open: [Item] = [
            Item(text: "Comments 2.1K", x: 0.04, y: 0.32, w: 0.4, h: 0.02),
            Item(text: "Shah Rukh at his best in this one", x: 0.12, y: 0.38, w: 0.8, h: 0.03),
            Item(text: "@someone · 3 days ago", x: 0.12, y: 0.42, w: 0.4, h: 0.015),
        ]
        _ = sheet.read(open)
        XCTAssertNil(sheet.read(open).title)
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

    func testRemixTitlesAreTitles() {
        var reader = ScreenTextInterpreter()
        let screen: [Item] = [
            Item(text: "Nuh Beats - \"Haare Haare\" (Remix)", x: 0.04, y: 0.36, w: 0.8, h: 0.028),
            Item(text: "1.2M views 2y ago", x: 0.04, y: 0.40, w: 0.4, h: 0.016),
            Item(text: "Nuh Beats", x: 0.16, y: 0.45, w: 0.2, h: 0.018),
            Item(text: "Subscribe", x: 0.7, y: 0.45, w: 0.2, h: 0.018),
        ]
        _ = reader.read(screen)
        XCTAssertEqual(reader.read(screen).title, "Nuh Beats - \"Haare Haare\" (Remix)")
    }

    func testCutShortSlowedTitleUnderAHandleLine() {
        var reader = ScreenTextInterpreter()
        let screen: [Item] = [
            Item(text: "SLOWED & REVERB", x: 0.3, y: 0.215, w: 0.4, h: 0.04),
            Item(text: "Peli Waar ft. Imran Khan (Slowed & Rev(e", x: 0.04, y: 0.352, w: 0.85, h: 0.022),
            Item(text: "@RedlineBasss 2.1M views 1y ago ...more", x: 0.04, y: 0.387, w: 0.7, h: 0.015),
        ]
        _ = reader.read(screen)
        XCTAssertEqual(reader.read(screen).title, "Peli Waar ft. Imran Khan (Slowed & Rev(e")
        XCTAssertEqual(MediaTitleParser.parse("Peli Waar ft. Imran Khan (Slowed & Rev(e").candidates.first?.title, "Peli Waar")
        XCTAssertEqual(MediaTitleParser.parse("Peli Waar ft. Imran Khan (Slowed & Reverb)").candidates.first?.title, "Peli Waar")
    }

    func testVocalsOnlyTitleNamesTheSong() {
        XCTAssertEqual(MediaTitleParser.parse("Teri Meri Prem Kahani (Vocals Only )...").candidates.first?.title, "Teri Meri Prem Kahani")
        XCTAssertEqual(MediaTitleParser.parse("Teri Meri Prem Kahani ( Vocals Only ) Without Music").candidates.first?.title.hasPrefix("Teri Meri Prem Kahani"), true)
    }

    func testVersionWordsAloneNameNoSong() {
        for overlay in ["VOCALS ONLY", "VOCALS ONLY JACAPELLA", "VOCALSIONLY LACAPELLA", "VOCALS ONLY PACAPELLA", "Slowed & Reverb", "Official Lyric Video"] {
            XCTAssertFalse(MediaTitleParser.namesASong(overlay), overlay)
        }
        XCTAssertTrue(MediaTitleParser.namesASong("Aaja We Mahiya - Imran Khan | Vocals Only"))
        XCTAssertTrue(MediaTitleParser.namesASong("月亮代表我的心"))
        XCTAssertEqual(MediaTitleParser.songWords("Aaja We Mahiya | Vocals Only"), ["aaja", "we", "mahiya"])
    }

    func testJunkIsNotATitle() {
        XCTAssertTrue(MediaTitleParser.parse("vocals only G").candidates.allSatisfy { $0.title.filter(\.isLetter).count >= 2 })
        XCTAssertTrue(ScreenTextInterpreter.notTitleWords.firstMatch(in: "Premium for 3 months", range: NSRange(location: 0, length: 20)) != nil)
    }

    func testMisreadCaptionsAreNotLyrics() {
        for junk in ["[irit] à R", "En at far À ER", "ac [i]"] {
            XCTAssertFalse(ScreenTextInterpreter.isReadableCaption(junk, language: .hindi), junk)
        }
        XCTAssertTrue(ScreenTextInterpreter.isReadableCaption("Haare haare hum to dil se haare", language: .hindi))
        XCTAssertTrue(ScreenTextInterpreter.isReadableCaption("हारे हारे हम तो दिल से हारे", language: .hindi))
        XCTAssertTrue(ScreenTextInterpreter.isReadableCaption("Te quiero mi amor", language: .spanish))
    }

    func testUnreadableCaptionsAreDropped() {
        for junk in ["TaeR a", "ar yEh Faey Si", "SH ài fan SRề", "a чо taer nui", "aRa аRt", "Heai ași à kinlal", "4 ac",
                     "151 ề", "G Ki) Ha Â À", "-XF 44341", "ER ER ER", "AR ER ER", "SINR AHE À JEÌ YŘ", "Kia] [ ai] faci", "ar pina]"] {
            XCTAssertTrue(ScreenTextInterpreter.looksGarbled(junk), junk)
        }
        for line in ["Tere bina zindagi se koi", "Kal ho na ho", "O re piya", "Tu hi re", "Te quiero mi amor", "Je t'aime à la folie",
                     "Coração não é tão simples", "Gönlüm şarkı söylüyor", "(Music)", "HAARE HAARE", "In the moonlit night I thought of you"] {
            XCTAssertFalse(ScreenTextInterpreter.looksGarbled(line), line)
        }
    }

    func testEnglishCaptionDetection() {
        XCTAssertTrue(ScreenTextInterpreter.looksEnglish("I am here for you, don't be afraid"))
        XCTAssertFalse(ScreenTextInterpreter.looksEnglish("main hoon na tere saath"))
    }

    func testChannelUnderTheTitle() {
        XCTAssertEqual(ScreenTextInterpreter.channel(in: "@farooqgotaudio 1.2M views 2y ago ...more"), "farooqgotaudio")
        XCTAssertEqual(ScreenTextInterpreter.channel(in: "FarooqGotAudio 45.2K subscribers"), "FarooqGotAudio")
        XCTAssertNil(ScreenTextInterpreter.channel(in: "Haare Haare (FarooqGotAudio Remix)"))
        XCTAssertNil(ScreenTextInterpreter.channel(in: "1.2M views 2y ago"))
    }

    func testPlaylistHeaderIsNotATitle() {
        var reader = ScreenTextInterpreter()
        let items = [ScreenTextInterpreter.Item(text: "Bollywood farooq 1/19", x: 0.05, y: 0.45, w: 0.5, h: 0.03),
                     ScreenTextInterpreter.Item(text: "Comments 106", x: 0.05, y: 0.52, w: 0.3, h: 0.02)]
        _ = reader.read(items)
        XCTAssertNil(reader.read(items).title)
        XCTAssertNotNil(ScreenTextInterpreter.notTitleWords.firstMatch(in: "Bollywood farooq 1/19", range: NSRange(location: 0, length: 21)))
        XCTAssertNil(ScreenTextInterpreter.notTitleWords.firstMatch(in: "Dil Ne Yeh Kaha Hai Dil Se (FarooqGotAudio)", range: NSRange(location: 0, length: 43)))
    }

    func testYouTubeButtonsAreNotCaptions() {
        XCTAssertFalse(ScreenTextInterpreter.isReadableCaption("In this video", language: .hindi))
        XCTAssertFalse(ScreenTextInterpreter.isReadableCaption("In this video >", language: .hindi))
        XCTAssertFalse(ScreenTextInterpreter.isReadableCaption("Up next", language: .english))
        XCTAssertFalse(ScreenTextInterpreter.isReadableCaption("له", language: .urdu))
        XCTAssertTrue(ScreenTextInterpreter.isReadableCaption("I will love you in this life", language: .english))
        XCTAssertTrue(ScreenTextInterpreter.isReadableCaption("main hoon na tere saath", language: .hindi))
    }

    func testTitleWithAHindiFirstPart() {
        let info = Item(text: "8.1M views 2y ago", x: 0.04, y: 0.43, w: 0.4, h: 0.016)
        // Read as Hindi: the whole row is the title.
        var reader = ScreenTextInterpreter()
        let hindi = Item(text: "बाज़ीगर मैं बाज़ीगर, दिलवालों का मैं दिलबर | Baazigar O Baazigar - 4K", x: 0.04, y: 0.37, w: 0.9, h: 0.028)
        XCTAssertEqual(reader.read([hindi, info]).title, hindi.text)
        // Misread (the reader doesn't know the letters): only the parts it read count.
        var other = ScreenTextInterpreter()
        let misread = Item(text: "Ba бN đак а Ik à | Baazigar O Baazigar - 4K | Shahrukh Khan", x: 0.04, y: 0.37, w: 0.9, h: 0.028)
        XCTAssertEqual(other.read([misread, info]).title, "Baazigar O Baazigar - 4K | Shahrukh Khan")
        // A scrap is not a title.
        var third = ScreenTextInterpreter()
        XCTAssertNil(third.read([Item(text: "S >", x: 0.04, y: 0.37, w: 0.1, h: 0.03), info]).title)
        XCTAssertNil(ScreenTextInterpreter.readablePartsOfTitle("Main Hoon Na - Full Song | Shah Rukh Khan | Josh 2000"))
    }
}
