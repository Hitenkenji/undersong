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

    /// Three ayahs of four 3-letter words, at the usual 0.12 s of voice a letter.
    func lettered() -> RecitationFollow {
        RecitationFollow(surah: 67, ayah: 1, word: 0, heardAt: 0, wordCounts: [4, 4, 4],
                         letters: [[3, 3, 3, 3], [3, 3, 3, 3], [3, 3, 3, 3]])
    }

    func testByVoiceItMovesOnByLetters() {
        let f = lettered()
        XCTAssertEqual(f.letterPace, 0.12, accuracy: 0.001)
        // From the middle of the first word (letter 1), 8 letters on.
        XCTAssertTrue(f.predicted(voiced: 1, pauses: []) == (1, 3))
        XCTAssertTrue(f.predicted(voiced: 0.3, pauses: []) == (1, 1))
    }

    func testByVoiceItWaitsAtTheAyahsEndForAPause() {
        let f = lettered()
        // This ayah should end after 1.32 s of voice: without a pause, it stays at its end.
        XCTAssertTrue(f.predicted(voiced: 1.6, pauses: []) == (1, 3))
        // A pause mid-ayah doesn't move it on.
        XCTAssertTrue(f.predicted(voiced: 1.6, pauses: [0.5]) == (1, 3))
        // The voice paused about where it ends and came back: the next ayah, from then.
        XCTAssertTrue(f.predicted(voiced: 1.6, pauses: [1.2]) == (2, 1))
        // No pause, but well past where it should end: a reciter running ayahs together.
        XCTAssertTrue(f.predicted(voiced: 2.2, pauses: []) == (2, 2))
        // Never past the end of the next ayah.
        XCTAssertTrue(f.predicted(voiced: 11, pauses: [1.2]) == (2, 3))
    }

    func testByVoiceItHoldsAtTheAyahsEndWhileSomethingElseIsSaid() {
        var f = lettered()
        XCTAssertTrue(f.predicted(voiced: 5, pauses: [1.2], holding: true) == (1, 3))
        f.waitsBetweenAyahs = true
        XCTAssertTrue(f.predicted(voiced: 5, pauses: [1.2]) == (1, 3))
    }

    func testThePacePerLetterIsLearntFromPlacesFarApart() {
        var f = lettered()
        f.seedVoiced(10)
        f.heard(ayah: 1, word: 2, at: 2, voicedTotal: 10.8)   // 6 letters: too few to learn from
        XCTAssertNil(f.secondsPerLetter)
        f.heard(ayah: 3, word: 2, at: 8, voicedTotal: 14.5)   // 30 letters in 4.5 s of voice
        XCTAssertEqual(f.secondsPerLetter ?? 0, 0.15, accuracy: 0.001)
        // Back (a repeat): learnt afresh from there.
        f.heard(ayah: 2, word: 0, at: 12, voicedTotal: 16)
        XCTAssertEqual(f.secondsPerLetter ?? 0, 0.15, accuracy: 0.001)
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
