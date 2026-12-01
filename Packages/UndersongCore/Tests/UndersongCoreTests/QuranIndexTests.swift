import XCTest
@testable import UndersongCore

final class QuranIndexTests: XCTestCase {
    let index = QuranIndex(ayahs: [
        (1, ["بسم الله الرحمن الرحيم", "الحمد لله رب العالمين", "الرحمن الرحيم", "مالك يوم الدين",
             "إياك نعبد وإياك نستعين", "اهدنا الصراط المستقيم", "صراط الذين أنعمت عليهم غير المغضوب عليهم ولا الضالين"]),
        (112, ["قل هو الله أحد", "الله الصمد", "لم يلد ولم يولد", "ولم يكن له كفوا أحد"]),
        (113, ["قل أعوذ برب الفلق", "من شر ما خلق", "ومن شر غاسق إذا وقب", "ومن شر النفاثات في العقد", "ومن شر حاسد إذا حسد"]),
        (114, ["قل أعوذ برب الناس", "ملك الناس", "إله الناس", "من شر الوسواس الخناس", "الذي يوسوس في صدور الناس", "من الجنة والناس"]),
    ].flatMap { surah in surah.1.enumerated().map { QuranIndex.Ayah(surah: surah.0, ayah: $0.offset + 1, text: $0.element) } })

    func heard(_ text: String) -> [HeardWord] {
        text.split(separator: " ").enumerated().map { HeardWord(text: String($0.element), time: Double($0.offset) * 0.6) }
    }

    func testFindsTheSurahAndAyahBeingRecited() {
        let m = index.match(heard("قل أعوذ برب الناس ملك الناس إله الناس"))
        XCTAssertEqual(m?.surah, 114)
        XCTAssertEqual(m?.ayah, 3)
        XCTAssertEqual(m?.firstAyah, 1)
        XCTAssertEqual(m?.word, 1, "the last word heard is the ayah's second")
    }

    func testTellsApartSurahsThatShareTheirWords() {
        let m = index.match(heard("ومن شر غاسق إذا وقب ومن شر النفاثات في العقد"))
        XCTAssertEqual(m?.surah, 113)
        XCTAssertEqual(m?.ayah, 4)
    }

    func testDiacriticsAndQuranicLettersAreFolded() {
        let m = index.match(heard("قُلْ هُوَ ٱللَّهُ أَحَدٌ ٱللَّهُ ٱلصَّمَدُ لَمْ يَلِدْ"))
        XCTAssertEqual(m?.surah, 112)
        XCTAssertEqual(m?.ayah, 3)
    }

    func testARecitationsOpeningDoesntPullTowardAlFatiha() {
        let m = index.match(heard("أعوذ بالله من الشيطان الرجيم بسم الله الرحمن الرحيم قل أعوذ برب الناس ملك الناس"))
        XCTAssertEqual(m?.surah, 114)
        XCTAssertEqual(m?.ayah, 2)
        XCTAssertNil(index.match(heard("أعوذ بالله من الشيطان الرجيم بسم الله الرحمن الرحيم")),
                     "the opening alone isn't a surah yet")
    }

    func testAlFatihaIsStillFoundAfterItsBasmala() {
        let m = index.match(heard("بسم الله الرحمن الرحيم الحمد لله رب العالمين الرحمن الرحيم مالك يوم الدين"))
        XCTAssertEqual(m?.surah, 1)
        XCTAssertEqual(m?.ayah, 4)
    }

    func testTheOpeningIsLeftOutEvenWithAWordMisheard() {
        let words = QuranIndex.withoutOpenings(heard("بسم الله الرحمان الرحيم قل هو الله أحد"))
        XCTAssertEqual(words.map(\.text), ["قل", "هو", "الله", "أحد"])
        XCTAssertEqual(QuranIndex.withoutOpenings(heard("قل أعوذ برب الفلق")).count, 4, "أعوذ in a surah stays")
    }

    func testALongSurahIsLinedUpOnlyWhereTheHeardWordsAre() {
        // 60 ayahs of 15 words: long enough to be lined up only around the heard words.
        let long = (1...60).map { a in QuranIndex.Ayah(surah: 2, ayah: a, text: (1...15).map { "w\(a)x\($0)" }.joined(separator: " ")) }
        let big = QuranIndex(ayahs: long + index.surahs[112]!)
        let words = (long[30].text + " " + long[31].text).split(separator: " ").prefix(22).joined(separator: " ")
        let region = big.region(of: 2, for: heard(words))
        XCTAssertTrue(region.contains(31) && region.contains(32), "\(region)")
        XCTAssertLessThan(region.count, 60)
        let m = big.match(heard(words))
        XCTAssertEqual(m?.surah, 2)
        XCTAssertEqual(m?.ayah, 32)
        XCTAssertEqual(m?.firstAyah, 31)
        XCTAssertEqual(m?.word, 6)
    }

    func testARecitationIsMostlyWordsOfTheQuranATalkIsNot() {
        XCTAssertGreaterThan(index.quranicShare(heard("قل أعوذ برب الفلق من شر ما خلق")), 0.9)
        XCTAssertLessThan(index.quranicShare(heard("آج ہم بات کریں گے کہ زندگی میں صبر کیوں ضروری ہے")), 0.3)
    }

    func testWordEndingsAsSpeechRecognitionWritesThemStillMatch() {
        // Al-A'la as Whisper wrote it: Persian letter shapes, final ى heard as ا or اه.
        let alAla = QuranIndex(ayahs: ["سبح اسم ربك الأعلى", "الذي خلق فسوى", "والذي قدر فهدى", "والذي أخرج المرعى",
                                       "فجعله غثاء أحوى", "سنقرئك فلا تنسى"].enumerated().map {
            QuranIndex.Ayah(surah: 87, ayah: $0.offset + 1, text: $0.element)
        } + index.surahs[112]!)
        let m = alAla.match(heard("اللذی خلق فسواه والذی قدر فهدا الَّذی اخرج المرعاة"), minimumWords: 4)
        XCTAssertEqual(m?.surah, 87)
        XCTAssertEqual(m?.ayah, 4)
        XCTAssertEqual(QuranIndex.fold("فسواه المرعاة تنسا"), QuranIndex.fold("فسوى المرعى تنسى"))
    }

    func testSpeechThatIsntQuranMatchesNothing() {
        XCTAssertNil(index.match(heard("آج ہم بات کریں گے کہ زندگی میں صبر کیوں ضروری ہے")))
    }

    func testASurahIsUntimedLyricsOneAyahPerLine() {
        let l = index.lyrics(surah: 112)
        XCTAssertEqual(l?.lines.count, 4)
        XCTAssertEqual(l?.isSynced, false)
        XCTAssertEqual(l?.language, .arabic)
    }
}
