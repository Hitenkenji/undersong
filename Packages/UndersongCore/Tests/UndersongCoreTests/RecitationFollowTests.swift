import XCTest
@testable import UndersongCore

final class RecitationFollowTests: XCTestCase {
    /// Four ayahs of 4 words.
    func follow(ayah: Int = 1, word: Int = 0, at time: TimeInterval = 0) -> RecitationFollow {
        RecitationFollow(surah: 87, ayah: ayah, word: word, heardAt: time, wordCounts: [4, 4, 4, 4])
    }

    func testBeforeThePaceIsKnownItLooksAheadCautiously() {
        let f = follow()
        XCTAssertTrue(f.predicted(at: 0) == (1, 0))
        // 6 s at 1.4 s a word: 4 words on, the next ayah's first word.
        XCTAssertTrue(f.predicted(at: 30) == (2, 0))
    }

    func testItNeverRunsPastTheNextAyah() {
        var f = follow()
        f.heard(ayah: 2, word: 0, at: 2)   // 4 words in 2 s: 0.5 s a word
        XCTAssertEqual(f.secondsPerWord, 0.5, accuracy: 0.001)
        XCTAssertTrue(f.predicted(at: 60) == (3, 3), "the end of the next ayah, not further")
    }

    func testTheLastAyahHoldsAtItsLastWord() {
        var f = follow(ayah: 4, word: 1, at: 0)
        f.heard(ayah: 4, word: 2, at: 3)
        XCTAssertTrue(f.predicted(at: 100) == (4, 3))
    }

    func testThePaceCanBeLearntFromTheVoicedSecondsAlone() {
        var f = follow()
        // 4 words in 6 s, 2 s of it a pause between the ayahs: 1 s a word of voice.
        f.heard(ayah: 2, word: 0, at: 6, elapsed: 4)
        XCTAssertEqual(f.secondsPerWord, 1, accuracy: 0.001)
        XCTAssertEqual(f.heardAt, 6)
        // Moved on by 2 voiced seconds: two words on, whatever the clock says.
        XCTAssertTrue(f.predicted(at: f.heardAt + 2) == (2, 2))
    }

    func testThePaceIsLearntOnlyGoingForward() {
        var f = follow(ayah: 2, word: 0, at: 0)
        f.heard(ayah: 3, word: 0, at: 4)   // 4 words in 4 s
        XCTAssertEqual(f.secondsPerWord, 1, accuracy: 0.001)
        f.heard(ayah: 2, word: 2, at: 8)   // heard again further back (a repeat)
        XCTAssertEqual(f.paceSamples, 1)
        XCTAssertEqual(f.ayah, 2)
    }

    func testWithATranslationAfterEachAyahItWaitsAtTheAyahsEnd() {
        var f = follow()
        f.waitsBetweenAyahs = true
        f.heard(ayah: 1, word: 2, at: 2)   // 2 words in 2 s
        XCTAssertEqual(f.secondsPerWord, 1, accuracy: 0.001)
        XCTAssertTrue(f.predicted(at: 60) == (1, 3), "the end of this ayah while the translation is read")
        // The next ayah after 15 s of translation: no pace learnt from the gap.
        f.heard(ayah: 2, word: 0, at: 17)
        XCTAssertEqual(f.paceSamples, 1)
        XCTAssertEqual(f.secondsPerWord, 1, accuracy: 0.001)
    }

    func testOtherSpeechSinceTheAyahHoldsItAtItsEnd() {
        let f = follow(ayah: 1, word: 3, at: 0)
        XCTAssertTrue(f.predicted(at: 5) == (2, 2), "the reciter carrying on into the next ayah")
        XCTAssertTrue(f.predicted(at: 5, holding: true) == (1, 3), "a translation heard since: the end of this ayah")
    }

    func testTheOverallPaceCountsThePauses() {
        var f = follow()
        XCTAssertNil(f.overallSecondsPerWord)
        f.heard(ayah: 3, word: 0, at: 32)   // 8 words in 32 s: 4 s a word, past the per-word cap
        XCTAssertEqual(f.overallSecondsPerWord ?? 0, 4, accuracy: 0.001)
        XCTAssertEqual(f.secondsPerWord, 2.5, accuracy: 0.001)
    }

    /// Three ayahs of four 3-letter words, at the usual 0.2 s of voice a letter.
    func lettered(word: Int = 0) -> RecitationFollow {
        RecitationFollow(surah: 67, ayah: 1, word: word, heardAt: 0, wordCounts: [4, 4, 4],
                         letters: [[3, 3, 3, 3], [3, 3, 3, 3], [3, 3, 3, 3]])
    }

    /// A pause `at` seconds of voice on, a second long unless said.
    func pause(_ at: TimeInterval, _ length: TimeInterval = 1) -> RecitationFollow.VoicePause {
        RecitationFollow.VoicePause(at: at, length: length)
    }

    func testByVoiceItMovesOnByLetters() {
        let f = lettered()
        XCTAssertEqual(f.letterPace, 0.2, accuracy: 0.001)
        // From the middle of the first word (letter 1), 5 letters on.
        XCTAssertTrue(f.predicted(voiced: 1.1, pauses: []) == (1, 2))
        XCTAssertTrue(f.predicted(voiced: 0.3, pauses: []) == (1, 0))
    }

    func testByVoiceItWaitsAtTheAyahsEndForAPause() {
        let f = lettered()
        // This ayah should end after 2.2 s of voice: without a pause, it stays at its end.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: []) == (1, 3))
        // A pause well before it should end doesn't move it on, nor a breath short of 85%.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(0.5)]) == (1, 3))
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(1.5, 0.4)]) == (1, 3))
        // The voice paused about where it ends and came back: the next ayah, from then.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(2.0)]) == (2, 1))
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(2.0, 0.5)]) == (2, 1), "a shorter one too, that near the end")
        // Not a breath much shorter than the reciter's end pause: Alafasy's 0.4 s ones, where
        // the pace put the end and his drawn-out last words were still to come.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(2.0, 0.4)]) == (1, 3))
        // No pause, but well past where it should end: a reciter running ayahs together.
        XCTAssertTrue(f.predicted(voiced: 4.5, pauses: []) == (1, 3), "an ayah's end is drawn out")
        XCTAssertTrue(f.predicted(voiced: 6.5, pauses: []) == (2, 3))
        // Not once the voice has stopped: the sound ended, or a pause not over yet.
        XCTAssertTrue(f.predicted(voiced: 6.5, pauses: [], voiceOn: false) == (1, 3))
        // Never past the end of the next ayah.
        XCTAssertTrue(f.predicted(voiced: 11, pauses: [pause(2.0)]) == (2, 3))
    }

    func testAPauseJustBeforeTheLastWordHeardEndsTheAyah() {
        // Heard at the ayah's last word, which was said a moment before its time says: the
        // pause after it began before then.
        let f = lettered(word: 3)
        XCTAssertTrue(f.predicted(voiced: 0.4, pauses: [pause(-0.3, 0.4)]) == (2, 1))
        XCTAssertTrue(f.predicted(voiced: 0.4, pauses: [pause(-1.5)]) == (1, 3), "a pause well before it is another one")
        // Mid-ayah, only a long pause after the place heard.
        XCTAssertTrue(lettered().predicted(voiced: 2.7, pauses: [pause(-0.3), pause(1.5, 0.4)]) == (1, 3))
        // Heard at the last word itself, drawn out: no running on without a pause until well
        // past its pace.
        XCTAssertTrue(f.predicted(voiced: 2.0, pauses: []) == (1, 3))
        XCTAssertTrue(f.predicted(voiced: 4.5, pauses: []) == (2, 3))
        // Heard at the word before the last: not a pause before it, nor a short one after.
        let g = lettered(word: 2)
        XCTAssertTrue(g.predicted(voiced: 1.0, pauses: [pause(-0.7, 0.39), pause(0.0, 0.40)]) == (1, 3))
        // A longer one after it: as likely the breath before the last word. The end once the
        // voice has gone on past the last word drawn out, or a pause after it.
        XCTAssertTrue(g.predicted(voiced: 1.0, pauses: [pause(-0.7, 0.39), pause(0.5, 0.6)]) == (1, 3))
        XCTAssertTrue(g.predicted(voiced: 2.1, pauses: [pause(-0.7, 0.39), pause(0.5, 0.6)]) == (2, 2))
        XCTAssertTrue(g.predicted(voiced: 1.6, pauses: [pause(-0.7, 0.39), pause(0.5, 0.6), pause(1.3, 0.8)]) == (2, 0))
        // A clear end at once.
        XCTAssertTrue(g.predicted(voiced: 1.0, pauses: [pause(0.5, 1.6)]) == (2, 0))
    }

    func testOnlyTheLastWordLeftItsDrawnOutToo() {
        // Heard at the word before the last (Sudais's "ضلال" before "كبير"), no pause yet:
        // not run on until 1.5 times the pace + 3 s, as at the last word.
        let g = lettered(word: 2)
        XCTAssertTrue(g.predicted(voiced: 2.8, pauses: []) == (1, 3))
        XCTAssertTrue(g.predicted(voiced: 4.6, pauses: []) == (2, 3))
        // Mid-ayah too (Husary's al-Mulk 1 from "على", four words left, ran on 2.5 s early).
        XCTAssertTrue(lettered(word: 1).predicted(voiced: 4.3, pauses: []) == (1, 3))
        XCTAssertTrue(lettered(word: 1).predicted(voiced: 5.6, pauses: []) == (2, 3))
    }

    func testADipInTheLastWordIsntTheAyahsEnd() {
        // Husary (end pause 2.9 s) heard at the last word: a 0.4 s dip as he draws it out
        // isn't the ayah's end; his pause after it is.
        var h = lettered(word: 3)
        h.noteEndPause(2.8)
        h.noteEndPause(3.0)
        XCTAssertTrue(h.predicted(voiced: 1.0, pauses: [pause(0.3, 0.4)]) == (1, 3))
        XCTAssertTrue(h.predicted(voiced: 1.2, pauses: [pause(0.3, 0.4), pause(0.9, 2.5)]) == (2, 0))
        // A reciter with short end pauses: a short one still ends it.
        XCTAssertTrue(lettered(word: 3).predicted(voiced: 1.0, pauses: [pause(0.3, 0.4)]) == (2, 1))
    }

    func testABreathAfterThePlaceHeardIsntTheAyahsEnd() {
        // Heard at the word before the last, the clip cut where the reciter paused after it:
        // held as the likely breath before the last word even without knowing that.
        let g = lettered(word: 2)
        XCTAssertTrue(g.predicted(voiced: 1.4, pauses: [pause(0.6, 0.5)]) == (1, 3))
        // A breath before the last word (Sudais's before al-Mulk 9's "كبير"): the last word
        // began after it, drawn out, and the pause after it ends the ayah.
        XCTAssertTrue(g.predicted(voiced: 1.4, pauses: [pause(0.6, 0.5)], breath: pause(0.6, 0.5)) == (1, 3))
        XCTAssertTrue(g.predicted(voiced: 3.0, pauses: [pause(0.6, 0.5)], breath: pause(0.6, 0.5)) == (1, 3), "the last word drawn out")
        XCTAssertTrue(g.predicted(voiced: 2.7, pauses: [pause(0.6, 0.5), pause(2.0, 0.5)], breath: pause(0.6, 0.5)) == (2, 1))
        // Further from the end: only that pause left out.
        let f = lettered(word: 1)
        XCTAssertTrue(f.predicted(voiced: 2.0, pauses: [pause(1.5, 0.6)]) == (2, 0))
        XCTAssertTrue(f.predicted(voiced: 2.0, pauses: [pause(1.5, 0.6)], breath: pause(1.5, 0.6)) == (1, 3))
        // Heard at the last word: a pause after it is its end, whatever the clip.
        XCTAssertTrue(lettered(word: 3).predicted(voiced: 0.9, pauses: [pause(0.2, 0.5)], breath: pause(0.2, 0.5)) == (2, 1))
    }

    func testFromHalfwayOnlyAClearlyLongPauseEndsTheAyah() {
        let f = lettered()
        // Breaths inside Ayat al-Kursi, as long as its ends' pauses, crossed it 3.5 to 14.5 s early.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(1.2, 0.3), pause(1.5, 1.0)]) == (1, 3))
        // A reciter finishing sooner than the pace said, with a long pause.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(1.2, 1.6)]) == (2, 2))
        // Not before halfway.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(0.9, 2.0)]) == (1, 3))
    }

    func testAVeryLongPauseEndsTheAyahFromAThirdOfTheWayOn() {
        let f = lettered()
        // Alafasy's 4.8 s pause, well before the pace said the ayah would end.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(0.7, 4.8)]) == (2, 3))
        // Not from its very start.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(0.5, 4.8)]) == (1, 3))
        // Not the sound stopped for longer.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(0.7, 9)]) == (1, 3))
        // Twice the reciter's own end pause: not Husary's 4 s.
        var h = lettered()
        h.noteEndPause(2.2)
        h.noteEndPause(2.4)
        XCTAssertTrue(h.predicted(voiced: 2.7, pauses: [pause(0.7, 4)]) == (1, 3))
        XCTAssertTrue(h.predicted(voiced: 2.7, pauses: [pause(0.7, 4.8)]) == (2, 3))
    }

    func testTheRecitersEndPauseIsLearnt() {
        var f = lettered()
        XCTAssertEqual(f.endPause, 0.8, accuracy: 0.001)
        f.noteEndPause(0.4)
        XCTAssertEqual(f.endPause, 0.6, accuracy: 0.001, "one heard, with the usual one")
        f.noteEndPause(0.42)
        XCTAssertEqual(f.endPause, 0.41, accuracy: 0.001)
        // Sudais's short pauses end an ayah where it should end.
        XCTAssertTrue(f.predicted(voiced: 2.7, pauses: [pause(2.0, 0.35)]) == (2, 1))
        // Husary's long ones: from halfway, only a pause as long as his at an ayah's end.
        var h = lettered()
        h.noteEndPause(2.2)
        h.noteEndPause(2.4)
        XCTAssertEqual(h.endPause, 2.3, accuracy: 0.001)
        XCTAssertTrue(h.predicted(voiced: 2.7, pauses: [pause(1.2, 1.8)]) == (1, 3))
        XCTAssertTrue(h.predicted(voiced: 2.7, pauses: [pause(1.2, 2.4)]) == (2, 2))
        // Nearly as long as theirs: Minshawi's 1.81 s at al-Mulk 5's end (76%), his learnt 2 s.
        var m = lettered()
        m.noteEndPause(2.0)
        m.noteEndPause(2.0)
        XCTAssertTrue(m.predicted(voiced: 2.7, pauses: [pause(1.7, 1.81)]) == (2, 1))
        XCTAssertTrue(m.predicted(voiced: 2.7, pauses: [pause(1.7, 1.6)]) == (1, 3))
        // Well past where the pace puts the end (132%), a pause of 0.6 s or more ends it,
        // however long the reciter's usually are; short of that (91%, 114%), not: the last word
        // drawn out.
        XCTAssertTrue(h.predicted(voiced: 3.2, pauses: [pause(2.9, 0.8)]) == (2, 0))
        XCTAssertTrue(h.predicted(voiced: 3.2, pauses: [pause(2.9, 0.5)]) == (1, 3))
        XCTAssertTrue(h.predicted(voiced: 2.7, pauses: [pause(2.5, 0.8)]) == (1, 3))
        XCTAssertTrue(h.predicted(voiced: 2.7, pauses: [pause(2.0, 1.0)]) == (1, 3))
    }

    func testTheReciterGoesOnInAnotherSurah() {
        var a = lettered()
        a.noteEndPause(2.2)
        a.noteEndPause(2.4)
        a.seedVoiced(0)
        a.heard(ayah: 2, word: 3, at: 5, elapsed: 5, voicedTotal: 8)
        XCTAssertEqual(a.letterPace, 16.0 / 61, accuracy: 0.001, "learnt: slower than the usual")
        var b = RecitationFollow(surah: 1, ayah: 2, word: 0, heardAt: 6, wordCounts: [4, 4], letters: [[3, 3, 3, 3], [3, 3, 3, 3]])
        b.carryReciter(from: a)
        XCTAssertEqual(b.endPause, a.endPause, accuracy: 0.001)
        XCTAssertEqual(b.letterPace, a.letterPace, accuracy: 0.001)
    }

    func testThePaceIsSeededFromTheWordsAPlaceWasFoundBy() {
        // Found at 2:3 from words that began at 1:0, 21 letters, 8 s of voice: (0.2 x 40 + 8) / 61.
        var f = RecitationFollow(surah: 67, ayah: 2, word: 3, heardAt: 10, wordCounts: [4, 4, 4],
                                 letters: [[3, 3, 3, 3], [3, 3, 3, 3], [3, 3, 3, 3]])
        f.seedPace(fromAyah: 1, word: 0, voiced: 2, voicedNow: 10)
        XCTAssertEqual(f.letterPace, 16.0 / 61, accuracy: 0.001)
        // Fewer than 8 letters apart: not enough to go on.
        var g = RecitationFollow(surah: 67, ayah: 1, word: 2, heardAt: 10, wordCounts: [4, 4, 4],
                                 letters: [[3, 3, 3, 3], [3, 3, 3, 3], [3, 3, 3, 3]])
        g.seedPace(fromAyah: 1, word: 0, voiced: 2, voicedNow: 4)
        XCTAssertEqual(g.letterPace, RecitationFollow.usualSecondsPerLetter, accuracy: 0.001)
    }

    func testABreathWhereTheMushafMarksAPauseIsntTheAyahsEnd() {
        // Ten 3-letter words, a pause marked after the 7th: from the first, 5.8 s of voice to
        // the end, 4 s to the mark.
        var f = RecitationFollow(surah: 67, ayah: 1, word: 0, heardAt: 0, wordCounts: [10, 4],
                                 letters: [Array(repeating: 3, count: 10), [3, 3, 3, 3]])
        // A long pause past halfway: unmarked, the end (the reciter quicker than the pace).
        XCTAssertTrue(f.predicted(voiced: 5.1, pauses: [pause(4.1, 1.8)]) == (2, 1))
        // Marked there, a breath at the mark (al-Mulk 3's "تفاوت ۖ").
        f.stops = [[6], []]
        XCTAssertTrue(f.predicted(voiced: 5.1, pauses: [pause(4.1, 1.8)]) == (1, 8))
        // The pause at its end still ends it.
        XCTAssertTrue(f.predicted(voiced: 6.6, pauses: [pause(4.1, 1.8), pause(5.9, 1.0)]) == (2, 1))
    }

    /// Al-Mulk 1 to 3 as the app counts their letters, and a short ayah after.
    func mulk(ayah: Int, word: Int) -> RecitationFollow {
        var f = RecitationFollow(surah: 67, ayah: ayah, word: word, heardAt: 0, wordCounts: [9, 11, 18, 4],
                                 letters: [[5, 4, 4, 5, 3, 3, 2, 3, 4], [4, 3, 5, 7, 7, 4, 4, 4, 3, 6, 6],
                                           [4, 3, 3, 6, 5, 2, 3, 2, 3, 6, 2, 5, 5, 5, 2, 3, 2, 4], [3, 3, 3, 3]])
        f.stops = [[], [7], [4, 11], []]
        return f
    }

    func testASlowRecitersPauseAtAMarkIsntTheAyahsEnd() {
        // Husary heard at al-Mulk 2's "ليبلوكم", 52 letters in from 17.2 s of voice: 0.33 s a
        // letter as heard, 0.274 learnt with the usual pace counted in.
        var h = mulk(ayah: 1, word: 0)
        h.noteEndPause(1.6)
        h.noteEndPause(1.8)
        h.seedVoiced(0)
        h.heard(ayah: 2, word: 4, at: 30, voicedTotal: 17.16)
        XCTAssertEqual(h.letterPace, 25.16 / 92, accuracy: 0.001)
        XCTAssertEqual(h.heardSecondsPerLetter ?? 0, 0.33, accuracy: 0.001)
        // His 1.6 s breath at "عملا ۚ" 6.8 s of voice on: nearer the end at 0.274 s a letter,
        // nearer the mark at 0.33. Not the end; the pause after "الغفور" is.
        XCTAssertEqual(h.predicted(voiced: 7.0, pauses: [pause(6.8, 1.6)]).ayah, 2)
        XCTAssertTrue(h.predicted(voiced: 11.5, pauses: [pause(6.8, 1.6), pause(11.0, 2.5)]) == (3, 0))
        // Unmarked, as before: a long pause past halfway ends it.
        var unmarked = h
        unmarked.stops = []
        XCTAssertEqual(unmarked.predicted(voiced: 7.0, pauses: [pause(6.8, 1.6)]).ayah, 3)
    }

    func testAPauseUsesUpTheMarkItsAt() {
        // Ten 3-letter words, a pause marked after the 7th: the mark 4 s of voice on, the end 5.8.
        var f = RecitationFollow(surah: 67, ayah: 1, word: 0, heardAt: 0, wordCounts: [10, 4],
                                 letters: [Array(repeating: 3, count: 10), [3, 3, 3, 3]])
        f.stops = [[6], []]
        // A breath at the mark, then a long pause a little after it: the reciter quicker than
        // the pace, at the end.
        XCTAssertTrue(f.predicted(voiced: 4.0, pauses: [pause(3.4, 1.8)]) == (1, 7))
        XCTAssertEqual(f.predicted(voiced: 4.8, pauses: [pause(3.4, 1.8), pause(4.4, 1.8)]).ayah, 2)
    }

    func testASlowReciterIsntRunOnSoon() {
        // Husary heard at al-Mulk 3's "هل" (ten letters left), 60 letters on from 19.8 s of
        // voice: 0.278 s a letter learnt, 0.33 heard. Still drawing out "فطور" 5.2 s on.
        var h = mulk(ayah: 2, word: 10)
        h.noteEndPause(2.5)
        h.noteEndPause(2.5)
        h.seedVoiced(10)
        h.heard(ayah: 3, word: 14, at: 30, voicedTotal: 29.8)
        XCTAssertEqual(h.letterPace, 0.278, accuracy: 0.001)
        XCTAssertTrue(h.predicted(voiced: 5.2, pauses: []) == (3, 17))
        XCTAssertEqual(h.predicted(voiced: 6.2, pauses: []).ayah, 3)
        XCTAssertEqual(h.predicted(voiced: 8.2, pauses: []).ayah, 4, "well past it, a reciter running ayahs together")
        XCTAssertTrue(h.predicted(voiced: 5.6, pauses: [pause(5.2, 2.5)]) == (4, 0))
    }

    func testFromABreathAfterThePlaceTheRestBeginsAtTheNextWord() {
        // Sudais heard at al-Mulk 9's "شيء" (0.171 s a letter learnt), the clip cut at his breath
        // 0.8 s on. Then "إن أنتم إلا في ضلال", a breath before "كبير" drawn out, and his end.
        var s = RecitationFollow(surah: 67, ayah: 1, word: 0, heardAt: 0, wordCounts: [18, 4],
                                 letters: [[5, 3, 2, 5, 4, 6, 5, 2, 3, 4, 2, 3, 2, 4, 3, 2, 4, 4], [3, 3, 3, 3]])
        s.noteEndPause(0.6)
        s.noteEndPause(0.6)
        s.seedVoiced(0)
        s.heard(ayah: 1, word: 11, at: 20, voicedTotal: 5.85)
        XCTAssertEqual(s.letterPace, 0.171, accuracy: 0.001)
        let breath = pause(0.8, 0.4)
        let pauses = [breath, pause(1.6, 1.0), pause(3.4, 0.4)]
        // From "شيء" as heard, the breath before "كبير" is 95% of the way: taken for the end.
        XCTAssertEqual(s.predicted(voiced: 3.6, pauses: Array(pauses.dropFirst())).ayah, 2)
        // From "إن" once the voice came back after the breath: 2.6 s into its 3.2.
        XCTAssertEqual(s.predicted(voiced: 3.6, pauses: pauses, breath: breath).ayah, 1)
        XCTAssertEqual(s.predicted(voiced: 5.0, pauses: pauses + [pause(4.6, 2.6)], breath: breath).ayah, 2)
        // A pause well after the place's word should have ended isn't where the clip was cut
        // after it: only that pause left out, as before.
        XCTAssertEqual(s.predicted(voiced: 3.6, pauses: [pause(1.2, 0.4), pause(3.4, 0.4)], breath: pause(1.2, 0.4)).ayah, 2)
    }

    func testAPauseWithAMomentOfSoundInItIsOnePause() {
        // Minshawi heard at al-Mulk 1's "كل شيء", "قدير" left: his pause at the end heard as
        // 1 s and 1.8 s with a tenth of a second of sound between, taken for a breath.
        let joined = RecitationFollow.joined([pause(0.5, 1.8), pause(0.4, 1.0)])
        XCTAssertEqual(joined.count, 1)
        XCTAssertEqual(joined[0].at, 0.4, accuracy: 0.001)
        XCTAssertEqual(joined[0].length, 2.9, accuracy: 0.001)
        XCTAssertTrue(lettered(word: 2).predicted(voiced: 0.8, pauses: [pause(0.4, 1.0), pause(0.5, 1.8)]) == (2, 0))
        // Further apart: a word between them, two pauses.
        XCTAssertEqual(RecitationFollow.joined([pause(0.4, 1.0), pause(0.8, 1.0)]).count, 2)
        // Not mid-ayah: Minshawi's stop at al-Mulk 9's "من شيء" (0.6 s and 1.4 s, a moment
        // apart), joined, ended it 12 words early.
        XCTAssertEqual(lettered().predicted(voiced: 2.0, pauses: [pause(1.2, 0.6), pause(1.35, 1.0)]).ayah, 1)
    }

    func testWithAWordLeftAClearPauseEndsTheAyahWhateverThePace() {
        // Long last words, a word left after the place heard: 1.8 s at the pace. A pause as long
        // as an end, a moment on, ends it; a breath doesn't.
        let f = RecitationFollow(surah: 67, ayah: 1, word: 0, heardAt: 0, wordCounts: [2, 2], letters: [[6, 6], [6, 6]])
        XCTAssertTrue(f.predicted(voiced: 1.0, pauses: [pause(0.6, 2.4)]) == (2, 0))
        XCTAssertEqual(f.predicted(voiced: 1.0, pauses: [pause(0.6, 0.5)]).ayah, 1)
    }

    func testALongerPauseJustAfterADipIsTheAyahsEnd() {
        // Sudais at al-Mulk 5's last word: a 0.4 s dip in it, then his 0.6 s end a moment on.
        // The next ayah from the end, not from the dip.
        XCTAssertTrue(lettered(word: 3).predicted(voiced: 2.0, pauses: [pause(0.0, 0.4), pause(0.9, 0.6)]) == (2, 1))
        XCTAssertTrue(lettered(word: 3).predicted(voiced: 2.0, pauses: [pause(0.0, 0.4)]) == (2, 3))
    }

    func testPastTheNextAyahOnlyWhileThePlaceIsFresh() {
        // 13 s of voice since the place heard, nothing placed since: no further than the next
        // ayah on pauses alone (Husary's breath at al-Mulk 5's mark ran the card into the 6th).
        XCTAssertEqual(lettered().predicted(voiced: 13, pauses: [pause(2.0, 0.6), pause(4.2, 0.6)]).ayah, 2)
        XCTAssertEqual(lettered().predicted(voiced: 4.6, pauses: [pause(2.0, 0.6), pause(4.2, 0.6)]).ayah, 3)
    }

    func testAClipsPauseWellPastTheEndIsntABreathAfterThePlace() {
        // Alafasy heard at al-Mulk 6's "جهنم", the next clip cut at his end 4.5 s of voice on and
        // heard as "موسیقی": not a breath after "جهنم", the ayah's end.
        XCTAssertEqual(lettered(word: 1).predicted(voiced: 2.8, pauses: [pause(2.5, 0.6)], breath: pause(2.5, 0.6)).ayah, 2)
    }

    func testWellPastTheLastWordsAShortPauseEndsTheAyah() {
        // Alafasy (end pause learnt as 2.4 s) heard at "من" before "فطور": his 0.8 s pause
        // between al-Mulk 3 and 4, 3.3 s of voice on.
        var a = lettered(word: 2)
        a.noteEndPause(2.4)
        a.noteEndPause(2.4)
        XCTAssertTrue(a.predicted(voiced: 4.0, pauses: [pause(3.3, 0.8)]) == (2, 1))
        // Not while the last word may still be being drawn out.
        XCTAssertTrue(a.predicted(voiced: 4.0, pauses: [pause(1.5, 0.8)]) == (1, 3))
    }

    func testSudaisBreathBeforeTheLastWordIsntTheEnd() {
        // Heard at al-Mulk 9's "ضلال" (his end pause 0.6 s), then his 0.6 s breath before
        // "كبير", drawn out 1.6 s, and his 2 s pause at the end.
        var s = RecitationFollow(surah: 67, ayah: 1, word: 16, heardAt: 0, wordCounts: [18, 4],
                                 letters: [[5, 3, 2, 5, 4, 6, 5, 2, 3, 4, 2, 3, 2, 4, 3, 2, 4, 4], [3, 3, 3, 3]])
        s.noteEndPause(0.6)
        s.noteEndPause(0.6)
        let breath = pause(1.1, 0.6)
        XCTAssertTrue(s.predicted(voiced: 2.1, pauses: [pause(-0.2, 0.4), breath]) == (1, 17))
        XCTAssertTrue(s.predicted(voiced: 2.6, pauses: [pause(-0.2, 0.4), breath]) == (1, 17))
        XCTAssertEqual(s.predicted(voiced: 3.0, pauses: [pause(-0.2, 0.4), breath, pause(2.7, 2.0)]).ayah, 2)
    }

    func testAPauseTooLongForABreathIsTheAyahsEnd() {
        // Alafasy heard as far as al-Mulk 1's "الملك", the clip cut at a 6.2 s pause: the ayah's
        // end, its last words unheard, not a breath after the place.
        let f = lettered(word: 1)
        XCTAssertTrue(f.predicted(voiced: 1.5, pauses: [pause(0.5, 3.0)], breath: pause(0.5, 3.0)) == (2, 1))
        XCTAssertTrue(f.predicted(voiced: 1.5, pauses: [pause(0.5, 3.0)], firstPlace: true, breath: pause(0.5, 3.0)) == (2, 1))
        XCTAssertTrue(f.predicted(voiced: 1.5, pauses: [pause(0.5, 0.5)], breath: pause(0.5, 0.5)) == (1, 3), "a breath")
    }

    func testShortAyahsEachEndingAtAPauseAreRunThrough() {
        let f = lettered()
        // The 1st ends at 2.0 s of voice, the 2nd 2.2 s of voice later (its 2.4 s, near enough).
        XCTAssertTrue(f.predicted(voiced: 4.6, pauses: [pause(2.0, 0.6), pause(4.2, 0.6)]) == (3, 0))
        // Not at a short breath, nor at a pause well before the 2nd should end.
        XCTAssertTrue(f.predicted(voiced: 4.6, pauses: [pause(2.0, 0.6), pause(4.2, 0.4)]) == (2, 3))
        XCTAssertTrue(f.predicted(voiced: 4.6, pauses: [pause(2.0, 0.6), pause(3.0, 0.6)]) == (2, 3))
        // Not at a long pause partway through the 2nd (Sudais's 2.6 s one at al-Mulk 9's end,
        // taken for the 10th's): the ayahs after the next end only near their end.
        XCTAssertTrue(f.predicted(voiced: 4.6, pauses: [pause(2.0, 0.6), pause(3.2, 2.6)]) == (2, 3))
        // Not from the first place alone.
        XCTAssertTrue(lettered(word: 3).predicted(voiced: 3.0, pauses: [pause(0.2, 1.0), pause(2.6, 1.0)], firstPlace: true) == (2, 3))
    }

    func testALongAyahsEndMoreThan12SecondsOnStillCounts() {
        // Twenty 3-letter words, 11.8 s of voice from the place heard to the end, then four.
        let f = RecitationFollow(surah: 2, ayah: 1, word: 0, heardAt: 0, wordCounts: [20, 4],
                                 letters: [Array(repeating: 3, count: 20), [3, 3, 3, 3]])
        XCTAssertTrue(f.predicted(voiced: 13, pauses: [pause(12.1, 0.6)]) == (2, 1))
        XCTAssertTrue(f.predicted(voiced: 13, pauses: []) == (1, 19))
    }

    func testWithOnlyTheFirstPlaceHeardAClearPauseEndsTheAyah() {
        let f = lettered(word: 3)
        XCTAssertTrue(f.predicted(voiced: 1.0, pauses: [pause(0.2, 0.5)], firstPlace: true) == (1, 3), "a breath, or the pause before a translation")
        XCTAssertTrue(f.predicted(voiced: 1.0, pauses: [pause(0.2, 1.0)], firstPlace: true) == (2, 1))
        XCTAssertTrue(lettered().predicted(voiced: 4.5, pauses: [], firstPlace: true) == (1, 3), "not by running on")
    }

    func testByVoiceItHoldsAtTheAyahsEndWhileSomethingElseIsSaid() {
        var f = lettered()
        XCTAssertTrue(f.predicted(voiced: 5, pauses: [pause(2.0)], holding: true) == (1, 3))
        f.waitsBetweenAyahs = true
        XCTAssertTrue(f.predicted(voiced: 5, pauses: [pause(2.0)]) == (1, 3))
    }

    func testThePacePerLetterIsLearntWithTheUsualOne() {
        var f = lettered()
        f.seedVoiced(10)
        f.heard(ayah: 1, word: 2, at: 2, voicedTotal: 10.8)   // 6 letters: too few to learn from
        XCTAssertNil(f.secondsPerLetter)
        // 30 letters in 4.5 s of voice, with the usual 0.2 as if over 40: 12.5 s over 70.
        f.heard(ayah: 3, word: 2, at: 8, voicedTotal: 14.5)
        XCTAssertEqual(f.secondsPerLetter ?? 0, 12.5 / 70, accuracy: 0.0001)
        // Back (a repeat): learnt afresh from there.
        f.heard(ayah: 2, word: 0, at: 12, voicedTotal: 16)
        XCTAssertEqual(f.secondsPerLetter ?? 0, 12.5 / 70, accuracy: 0.0001)
    }

    func testLettersThatDontFitTheWordsAreLeftOut() {
        let f = RecitationFollow(surah: 1, ayah: 1, word: 0, heardAt: 0, wordCounts: [2], letters: [[3]])
        XCTAssertEqual(f.letters, [[1, 1]])
        XCTAssertEqual(f.letterPace, f.secondsPerWord, accuracy: 0.001)
    }

    func testAbsolutePlaces() {
        let f = follow()
        XCTAssertEqual(f.absolute(ayah: 1, word: 0), 0)
        XCTAssertEqual(f.absolute(ayah: 3, word: 2), 10)
    }
}
