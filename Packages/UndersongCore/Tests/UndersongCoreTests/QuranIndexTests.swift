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
