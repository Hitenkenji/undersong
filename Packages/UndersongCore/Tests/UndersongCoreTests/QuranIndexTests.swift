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

    func testBlessingsSaidInATalkArentRecitation() {
        // Urdu spellings (ی, ہ) as Whisper writes them in an Urdu clip.
        let words = QuranIndex.withoutHonorifics(heard("صحابہ رضی اللہ عنہم إن الإنسان لفي خسر"))
        XCTAssertEqual(words.map(\.text), ["صحابہ", "إن", "الإنسان", "لفي", "خسر"])
        XCTAssertEqual(QuranIndex.withoutHonorifics(heard("اللہ تعالیٰ نے فرمایا")).count, 4, "Allah alone stays")
    }

    func testTheClosingSaidAfterARecitationIsntOne() {
        XCTAssertEqual(QuranIndex.withoutHonorifics(heard("صدق الله العظيم وقال النبي")).map(\.text), ["وقال", "النبي"])
        XCTAssertEqual(QuranIndex.withoutHonorifics(heard("وآخر دعوانا أن الحمد لله رب العالمين")).map(\.text), ["وآخر", "دعوانا", "أن"])
        // Al-Fatiha recited: its second ayah goes on into the third.
        XCTAssertEqual(QuranIndex.withoutHonorifics(heard("الحمد لله رب العالمين الرحمن الرحيم")).count, 6)
        // Just after a basmala, in a recitation being followed: Al-Fatiha's second, a misheard
        // word before it at most.
        XCTAssertEqual(QuranIndex.withoutHonorifics(heard("حين الحمد لله رب العالمين"), keepingPraiseWithin: 3).count, 5)
        XCTAssertEqual(QuranIndex.withoutHonorifics(heard("وآخر دعوانا أن الحمد لله رب العالمين"), keepingPraiseWithin: 3).count, 3)
    }

    func testARefrainIsntUnique() {
        let refrain = QuranIndex(ayahs: ["فبأي آلاء ربكما تكذبان", "خلق الإنسان", "فبأي آلاء ربكما تكذبان"].enumerated()
            .map { QuranIndex.Ayah(surah: 55, ayah: $0.offset + 1, text: $0.element) })
        XCTAssertFalse(refrain.isUnique(surah: 55, ayah: 1))
        XCTAssertTrue(refrain.isUnique(surah: 55, ayah: 2))
        XCTAssertTrue(index.isUnique(surah: 113, ayah: 2))
    }

    func testLinesWordsUpWithTheSurahTheTitleNames() {
        let words = heard("قل أعوذ برب الفلق من شر ما خلق")
        XCTAssertEqual(index.match(words, inSurah: 113)?.ayah, 2)
        XCTAssertNil(index.match(words, inSurah: 114), "not lined up with another surah")
        XCTAssertNil(index.match(words, inSurah: 67), "a surah the index doesn't have")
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

    func testAnOpeningCutOffAtTheWindowsStartIsLeftOutToo() {
        let words = QuranIndex.withoutOpenings(heard("بالله من الشيطان الرجيم الرحمن علم القرآن"))
        XCTAssertEqual(words.map(\.text), ["الرحمن", "علم", "القرآن"])
        XCTAssertEqual(QuranIndex.withoutOpenings(heard("الحمد لله رب العالمين الرحمن الرحيم")).count, 6,
                       "two of the basmala's words in Al-Fatiha stay")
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

    func testASlowRecitationIsFoundFromAFewWordsBetweenLongPauses() {
        // Ar-Rahman recited slowly: a few words per clip, misheard ones among them, and
        // the ayahs between never heard.
        let rahman = QuranIndex(ayahs: ["الرحمن", "علم القرآن", "خلق الإنسان", "علمه البيان", "الشمس والقمر بحسبان",
                                        "والنجم والشجر يسجدان", "والسماء رفعها ووضع الميزان", "ألا تطغوا في الميزان"].enumerated().map {
            QuranIndex.Ayah(surah: 55, ayah: $0.offset + 1, text: $0.element)
        } + index.surahs.values.flatMap { $0 })
        let words = [("رحمن", 50.0), ("علم", 50.6), ("القرآن", 51.2), ("والنجم", 80.0), ("والشجو", 80.6), ("يسمى", 81.2),
                     ("لا", 108.0), ("تطغوا", 108.6), ("في", 109.2), ("النار", 109.8)].map { HeardWord(text: $0.0, time: $0.1) }
        let m = rahman.match(words, minimumWords: 4, minimumConfidence: 0.6)
        XCTAssertEqual(m?.surah, 55)
        XCTAssertEqual(m?.ayah, 8)
        // The same words said without pauses are a talk's, not a recitation skipping ayahs.
        let quick = words.enumerated().map { HeardWord(text: $0.element.text, time: Double($0.offset) * 0.6) }
        XCTAssertNil(rahman.match(quick, minimumWords: 4, minimumConfidence: 0.6))
    }

    func testARecitationIsPickedUpAgainAmongOtherSpeech() {
        let alAla = QuranIndex(ayahs: ["سبح اسم ربك الأعلى", "الذي خلق فسوى", "والذي قدر فهدى", "والذي أخرج المرعى",
                                       "فجعله غثاء أحوى", "سنقرئك فلا تنسى"].enumerated().map {
            QuranIndex.Ayah(surah: 87, ayah: $0.offset + 1, text: $0.element)
        } + index.surahs[112]!)
        // Ayah 2's meaning read in Urdu, then ayah 3.
        let m = alAla.match(heard("جس نے پیدا کیا پھر ٹھیک بنایا والذی قدر فهدی"), surah: 87, around: 2)
        XCTAssertEqual(m?.ayah, 3)
        XCTAssertNil(alAla.match(heard("جس نے پیدا کیا پھر ٹھیک بنایا"), surah: 87, around: 2))
    }

    func testOnlyTheRecitedWordsOfAClipAreKept() {
        let alAla = QuranIndex(ayahs: ["سبح اسم ربك الأعلى", "الذي خلق فسوى", "والذي قدر فهدى", "والذي أخرج المرعى",
                                       "فجعله غثاء أحوى", "سنقرئك فلا تنسى"].enumerated().map {
            QuranIndex.Ayah(surah: 87, ayah: $0.offset + 1, text: $0.element)
        } + index.surahs[112]!)
        // Ayah 2, then its meaning in Urdu, in one clip: the ayah's words.
        XCTAssertEqual(alAla.recitedWords(heard("الذی خلق فسوا جس نے پیدا کیا پھر ٹھیک بنایا")).map(\.text), ["الذی", "خلق", "فسوا"])
        // A recited clip, two ayahs in it, as Whisper spells them: all of it.
        XCTAssertEqual(alAla.recitedWords(heard("والذی قدر فہدا والذی اخرج المرعی")).count, 6)
        // Two of the Quran's words in a row among other speech: not enough.
        XCTAssertTrue(alAla.recitedWords(heard("آج ہم بات کریں گے قل هو کہ زندگی میں")).isEmpty)
        // Three of the Quran's words, but not in its order: a talk's.
        let words = QuranIndex(ayahs: ["سلام قولا من رب رحيم", "عن النبإ العظيم", "ما عليه من حسابهم"].enumerated().map {
            QuranIndex.Ayah(surah: 36, ayah: $0.offset + 1, text: $0.element)
        })
        XCTAssertTrue(words.recitedWords(heard("تو نبی علیہ السلام نے کہا کہ")).isEmpty)
        // A talk's phrase before an ayah in a clip that's mostly the Quran's words: the ayah.
        XCTAssertEqual(words.recitedWords(heard("تو نبی علیہ السلام سلام قولا من رب"), run: .max).map(\.text), ["سلام", "قولا", "من", "رب"])
        XCTAssertEqual(words.recitedWords(heard("پھر اس نے سلام قولا من رب کہا")).count, 4)
        // A short ayah on its own, and half of one before other speech: two words found
        // together only there.
        XCTAssertEqual(alAla.recitedWords(heard("فجعله غثاء"), run: .max).count, 2)
        XCTAssertEqual(alAla.recitedWords(heard("قدر فہدا پلانا اتنا اہم کام ہے")).map(\.text), ["قدر", "فہدا"])
        XCTAssertTrue(alAla.hasRarePair(heard("والذی قدر فہدا")))
        XCTAssertFalse(index.hasRarePair(heard("من شر من شر")), "a pair found in many places")
    }

    func testASpacedRecitationIsFoundFromItsAyahsAlone() {
        let alAla = QuranIndex(ayahs: ["سبح اسم ربك الأعلى", "الذي خلق فسوى", "والذي قدر فهدى", "والذي أخرج المرعى",
                                       "فجعله غثاء أحوى", "سنقرئك فلا تنسى"].enumerated().map {
            QuranIndex.Ayah(surah: 87, ayah: $0.offset + 1, text: $0.element)
        } + index.surahs[112]!)
        // Ayahs 1 and 2, each with a translation after it that was left out: 15 s apart.
        let words = [("سبح", 10.0), ("اسم", 10.6), ("ربك", 11.2), ("الذي", 25.0), ("خلق", 25.6), ("فسوى", 26.2)]
            .map { HeardWord(text: $0.0, time: $0.1) }
        let m = alAla.match(words, minimumWords: 5, minimumConfidence: 0.7)
        XCTAssertEqual(m?.surah, 87)
        XCTAssertEqual(m?.ayah, 2)
        XCTAssertEqual(m?.firstAyah, 1)
        XCTAssertEqual(m?.heardAt, 26.2)
    }

    func testTheArticleIsFoldedAway() {
        XCTAssertEqual(QuranIndex.fold("الرحمن علم القرآن"), QuranIndex.fold("رحمن علم قرآن"))
        XCTAssertEqual(QuranIndex.fold("الله"), "الله", "a short word keeps its letters")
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

    func testAfterABasmalaASurahsStartIsFound() {
        let m = index.matchOpening(heard("رحیم قل هو الله احد"))
        XCTAssertEqual(m?.surah, 112)
        XCTAssertEqual(m?.ayah, 1)
        XCTAssertEqual(m?.confidence ?? 0, 1, accuracy: 0.001, "the basmala's last word heard again isn't counted")
        XCTAssertNil(index.matchOpening(heard("ومن شر حاسد إذا حسد")), "not a surah's start")
        XCTAssertNil(index.matchOpening(heard("قل أعوذ برب"), unique: true), "Al-Falaq's or An-Nas's")
        XCTAssertEqual(index.matchOpening(heard("قل أعوذ برب الناس"), unique: true)?.surah, 114)
    }

    func testTheMiddleOfAFirstAyahIsntASurahsStart() {
        let two = QuranIndex(ayahs: [
            (64, ["يسبح لله ما في السماوات وما في الأرض له الملك وله الحمد وهو على كل شيء قدير",
                  "هو الذي خلقكم فمنكم كافر ومنكم مؤمن والله بما تعملون بصير"]),
            (67, ["تبارك الذي بيده الملك وهو على كل شيء قدير",
                  "الذي خلق الموت والحياة ليبلوكم أيكم أحسن عملا وهو العزيز الغفور"]),
        ].flatMap { surah in surah.1.enumerated().map { QuranIndex.Ayah(surah: surah.0, ayah: $0.offset + 1, text: $0.element) } })
        // At-Taghabun's "له الملك وله الحمد وهو", 8 words in: Husary's al-Mulk was shown as it for 49 s.
        XCTAssertNil(two.matchOpening(heard("له الملك وهو"), unique: true))
        // Al-Mulk's start, a word lost between short clips.
        XCTAssertEqual(two.matchOpening(heard("تبارك الذي الملك وهو"), unique: true)?.surah, 67)
        // A word cut off at a clip's end ("بيـ..."), the rest of it misheard in the next ("له"):
        // left out, not counted against the match.
        XCTAssertEqual(two.matchOpening(heard("تبارك الذي بيـ... له الملك وهو-"), unique: true)?.surah, 67)
    }

    func testAWordCutOffAtAClipsEndIsLeftOut() {
        XCTAssertEqual(QuranIndex.fold("بيـ..."), "")
        XCTAssertEqual(QuranIndex.fold("تبارك الذي بيـ"), QuranIndex.fold("تبارك الذي"))
        XCTAssertEqual(QuranIndex.fold("بيـده"), QuranIndex.fold("بيده"), "a tatweel inside a word stays a word")
        XCTAssertEqual(QuranIndex.folded(heard("الذي بيـ... الملك")).map(\.text), [QuranIndex.fold("الذي"), QuranIndex.fold("الملك")])
    }

    func testOfTwoPlacesAsFullTheCloserWordsWin() {
        let three = QuranIndex(ayahs: [
            (25, ["تبارك الذي نزل الفرقان على عبده ليكون للعالمين نذيرا",
                  "الذي له ملك السماوات والأرض ولم يتخذ ولدا ولم يكن له شريك في الملك وخلق كل شيء فقدره تقديرا"]),
            (67, ["تبارك الذي بيده الملك وهو على كل شيء قدير",
                  "الذي خلق الموت والحياة ليبلوكم أيكم أحسن عملا وهو العزيز الغفور"]),
            (112, ["قل هو الله أحد", "الله الصمد"]),
        ].flatMap { surah in surah.1.enumerated().map { QuranIndex.Ayah(surah: surah.0, ayah: $0.offset + 1, text: $0.element) } })
        // Husary's al-Mulk in short clips, its 1st ayah's middle lost ("ك الذي به.", "له الملك"):
        // as full across Al-Furqan's first two ayahs, twenty words apart after the pauses, and
        // shown as Al-Furqan 2 for 1.8 s.
        let words = [("تبارك", 5.5), ("الذي", 7.0), ("وعلى", 11.0), ("كل", 13.0)].map { HeardWord(text: $0.0, time: $0.1) }
        let found = three.match(words, minimumWords: 3, minimumConfidence: 0.9)
        XCTAssertEqual(found?.surah, 67)
        XCTAssertEqual(found?.ayah, 1)
        XCTAssertEqual(three.matchOpening(words, unique: true)?.surah, 67, "not two surahs' starts as good")
        // Two words alike in both, then "بيده" cut off where the clip ended: al-Mulk's.
        XCTAssertNil(three.matchOpening(heard("تبارك الذي"), unique: true))
        let cut = three.matchOpening(heard("تبارك الذي بيـ-"), unique: true)
        XCTAssertEqual(cut?.surah, 67)
        XCTAssertEqual(cut?.word, 2)
        XCTAssertEqual(three.matchOpening(heard("تبارك ك الذي بيـ..."), unique: true)?.surah, 67, "with the clip's overlap")
        XCTAssertNil(three.matchOpening(heard("تبارك الذي قلـ-"), unique: true), "the start of neither's next word")
        // Scribe writing the cut-off start whole, with a full stop ("ك الذي بي."): al-Mulk's too.
        XCTAssertEqual(three.matchOpening(heard("تبارك ك الذي بي."), unique: true)?.surah, 67)
        XCTAssertEqual(three.matchOpening(heard("تبارك الذي نز."), unique: true)?.surah, 25)
        XCTAssertNil(three.matchOpening(heard("تبارك الذي بي"), unique: true), "without the stop, a word lined up with nothing")
        XCTAssertEqual(three.matchOpening(heard("تبارك الذي بيده."), unique: true)?.word, 2, "a whole word, lined up as itself")
        // "له الملك" in a clip of its own, read on from the clips before it: two short words as
        // folded ("له ملك"), but not as said.
        let clips = [("تبارك", 5.5), ("ك", 6.8), ("الذي", 7.4), ("به.", 8.6), ("له", 10.0), ("الملك", 10.8)]
            .map { HeardWord(text: $0.0, time: $0.1) }
        XCTAssertEqual(three.recitedWords(clips, run: .max).suffix(2).map(\.text), ["له", "الملك"])
    }

    func testTwoWordsInARowFoundInFewSurahsBringThoseIn() {
        // Words alone point elsewhere (three made-up surahs hold them all, out of order);
        // "تبارك الذي", two of them in a row, only al-Mulk.
        let five = QuranIndex(ayahs: [
            (2, ["الذي وعلى بي له تبارك كل الملك"]),
            (3, ["تبارك له بي وعلى الذي الملك كل"]),
            (5, ["الملك وعلى تبارك بي له الذي كل"]),
            (67, ["تبارك الذي بيده الملك وهو على كل شيء قدير",
                  "الذي خلق الموت والحياة ليبلوكم أيكم أحسن عملا وهو العزيز الغفور"]),
            (112, ["قل هو الله أحد", "الله الصمد"]),
        ].flatMap { surah in surah.1.enumerated().map { QuranIndex.Ayah(surah: surah.0, ayah: $0.offset + 1, text: $0.element) } })
        // Husary's al-Mulk in short clips, "بيده" cut in half: al-Mulk was ninth by its words.
        let words = [("تبارك", 5.5), ("الذي", 7.4), ("بيـ-", 8.4), ("له", 9.3), ("الملك", 10.2), ("وعلى", 11.5), ("كل.", 13.0)]
            .map { HeardWord(text: $0.0, time: $0.1) }
        XCTAssertTrue(five.candidateSurahs(for: words).contains(67))
        XCTAssertEqual(five.match(words, minimumWords: 5, minimumConfidence: 0.6)?.surah, 67)
    }

    func testClipsHeardAgainAreReadOnce() {
        let kept = QuranIndex.withoutRepeatedWords(["لا إله إلا هو الحسن", "حي القيوم", "لا إله إلا هو الحسن", "حي القيوم لا تأخذه سنة"])
        XCTAssertEqual(kept.map(\.text), ["لا إله إلا هو الحسن", "حي القيوم", "", "لا تأخذه سنة"])
        XCTAssertEqual(kept[2].from, 1, accuracy: 0.001)
        XCTAssertEqual(kept[3].from, 0.4, accuracy: 0.001)
        // One word said again isn't a clip heard again.
        XCTAssertEqual(QuranIndex.withoutRepeatedWords(["ولا نوم", "لا تأخذه"]).map(\.text), ["ولا نوم", "لا تأخذه"])
    }

    func testTheBasmalasEndIsFound() {
        func words(_ text: String) -> [HeardWord] {
            text.split(separator: " ").enumerated().map { HeardWord(text: String($0.element), time: Double($0.offset)) }
        }
        XCTAssertEqual(QuranIndex.basmalaEnd(in: words("أعوذ بالله من الشيطان الرجيم بسم الله الرحمن الرحيم تبارك الذي")), 9)
        XCTAssertEqual(QuranIndex.basmalaEnd(in: words("بسم الله الرحمن الرحيم")), 4)
        // Whisper's Farsi letters, and the first word lost at the clip's start.
        XCTAssertEqual(QuranIndex.basmalaEnd(in: words("الله الرحمن الرحیم")), 3)
        // The ta'awwudh alone: its last word only looks like the basmala's.
        XCTAssertNil(QuranIndex.basmalaEnd(in: words("أعوذ بالله من الشيطان الرجيم")))
        XCTAssertNil(QuranIndex.basmalaEnd(in: words("الرحمن الرحيم مالك يوم الدين")))
    }

    func testTheMushafsPlacesToPauseAreFound() {
        let mulk3 = "ٱلَّذِي خَلَقَ سَبۡعَ سَمَٰوَٰتࣲ طِبَاقࣰاۖ مَّا تَرَىٰ فِي خَلۡقِ ٱلرَّحۡمَٰنِ مِن تَفَٰوُتࣲۖ فَٱرۡجِعِ ٱلۡبَصَرَ هَلۡ تَرَىٰ مِن فُطُورࣲ"
        XCTAssertEqual(QuranIndex.waqfStops(uthmani: mulk3, words: 18), [4, 11])
        // Ayat al-Kursi's eight; the one on its last word isn't a stop inside it.
        let kursi = "ٱللَّهُ لَآ إِلَٰهَ إِلَّا هُوَ ٱلۡحَيُّ ٱلۡقَيُّومُۚ لَا تَأۡخُذُهُۥ سِنَةࣱ وَلَا نَوۡمࣱۚ لَّهُۥ مَا فِي ٱلسَّمَٰوَٰتِ وَمَا فِي ٱلۡأَرۡضِۗ مَن ذَا ٱلَّذِي يَشۡفَعُ عِندَهُۥٓ إِلَّا بِإِذۡنِهِۦۚ يَعۡلَمُ مَا بَيۡنَ أَيۡدِيهِمۡ وَمَا خَلۡفَهُمۡۖ وَلَا يُحِيطُونَ بِشَيۡءࣲ مِّنۡ عِلۡمِهِۦٓ إِلَّا بِمَا شَآءَۚ وَسِعَ كُرۡسِيُّهُ ٱلسَّمَٰوَٰتِ وَٱلۡأَرۡضَۖ وَلَا يَـُٔودُهُۥ حِفۡظُهُمَاۚ وَهُوَ ٱلۡعَلِيُّ ٱلۡعَظِيمُ"
        XCTAssertEqual(QuranIndex.waqfStops(uthmani: kursi, words: 50), [6, 11, 18, 25, 31, 39, 43, 46])
        // Split differently from the plain text: by their share of the way.
        XCTAssertEqual(QuranIndex.waqfStops(uthmani: "أ بۖ ج د", words: 8), [3])
        XCTAssertEqual(QuranIndex.waqfStops(uthmani: "أ ب جۖ", words: 3), [])
    }
}
