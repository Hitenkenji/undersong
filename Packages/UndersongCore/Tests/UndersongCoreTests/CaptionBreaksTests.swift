import XCTest
@testable import UndersongCore

final class CaptionBreaksTests: XCTestCase {
    /// Words said `gap` seconds apart, from `start`.
    private func words(_ text: String, start: TimeInterval = 0, gap: TimeInterval = 0.4) -> [HeardWord] {
        text.split(separator: " ").enumerated().map { HeardWord(text: String($1), time: start + Double($0) * gap) }
    }

    private func lines(_ parts: [[HeardWord]]) -> [String] {
        parts.map { $0.map(\.text).joined(separator: " ") }
    }

    func testSteadySpeechStaysOneLine() {
        let heard = words("bugün hava çok güzel değil mi bence de")
        XCTAssertEqual(lines(CaptionBreaks.split(heard)), ["bugün hava çok güzel değil mi bence de"])
    }

    func testAPauseStartsANewLine() {
        // Someone answers after a second and a half's silence.
        let heard = words("ne zaman geliyorsun yarın", start: 0) + words("belki cumartesi günü gelirim", start: 3.6)
        XCTAssertEqual(lines(CaptionBreaks.split(heard)), ["ne zaman geliyorsun yarın", "belki cumartesi günü gelirim"])
    }

    func testASentenceEndStartsANewLine() {
        let heard = words("nasılsın bugün iyi misin? iyiyim sağ ol sen")
        XCTAssertEqual(lines(CaptionBreaks.split(heard)), ["nasılsın bugün iyi misin?", "iyiyim sağ ol sen"])
    }

    func testUrduAndArabicFullStops() {
        XCTAssertTrue(CaptionBreaks.endsSentence("ہے۔"))
        XCTAssertTrue(CaptionBreaks.endsSentence("كيف؟"))
        XCTAssertTrue(CaptionBreaks.endsSentence("है।"))
        XCTAssertTrue(CaptionBreaks.endsSentence("好。"))
        XCTAssertFalse(CaptionBreaks.endsSentence("hello,"))
        let heard = words("آپ کیسے ہیں؟ میں ٹھیک ہوں شکریہ")
        XCTAssertEqual(lines(CaptionBreaks.split(heard)), ["آپ کیسے ہیں؟", "میں ٹھیک ہوں شکریہ"])
    }

    func testAShortReplyStaysWithItsNeighbour() {
        // "Evet." alone is too short to read or translate on its own: it stays with what
        // follows rather than becoming a line of one word.
        let heard = words("evet.", start: 0) + words("ama önce annemi aramam lazım", start: 2.5)
        XCTAssertEqual(CaptionBreaks.split(heard).count, 1)
        // And a pause right before the last two words doesn't strand them.
        let tail = words("dün akşam sinemaya gittik", start: 0) + words("çok güzeldi", start: 4)
        XCTAssertEqual(CaptionBreaks.split(tail).count, 1)
    }

    func testSeveralTurnsInOneLongClip() {
        // A clip that caught up after a slow connection: three turns.
        let heard = words("akşam yemeğe ne yapalım", start: 0)
            + words("bilmiyorum makarna olabilir", start: 4)
            + words("tamam ben alışverişe giderim", start: 8)
        XCTAssertEqual(lines(CaptionBreaks.split(heard)),
                       ["akşam yemeğe ne yapalım", "bilmiyorum makarna olabilir", "tamam ben alışverişe giderim"])
    }

    func testNothingHeard() {
        XCTAssertTrue(CaptionBreaks.split([]).isEmpty)
    }

    func testALineLeftMidClauseBreaksWhereTheClauseDoes() {
        // A short clause the next caption starts with ends the line before.
        XCTAssertTrue(CaptionBreaks.rebreak("Allah Taala has created heaven with difficulty and hell", "with desire, those who follow the desire")
            == ("Allah Taala has created heaven with difficulty and hell with desire,", "those who follow the desire"))
        // Words that leave the line before open start the next instead.
        XCTAssertTrue(CaptionBreaks.rebreak("they would ignore it, make a mockery of it and would not", "listen to it while playing around")
            == ("they would ignore it, make a mockery of it", "and would not listen to it while playing around"))
        XCTAssertTrue(CaptionBreaks.rebreak("then heaven is very easy in the same way and if", "he has a good relationship with a wise Khateeb")
            == ("then heaven is very easy in the same way", "and if he has a good relationship with a wise Khateeb"))
        XCTAssertTrue(CaptionBreaks.rebreak("we should be very afraid, we", "should keep the fear of Allah in our heart")
            == ("we should be very afraid,", "we should keep the fear of Allah in our heart"))
        // A line that ends a sentence or a clause, or ends on a word that can end one: as they came.
        XCTAssertTrue(CaptionBreaks.rebreak("then still he will say,", "Sir, it is a big thing") == ("then still he will say,", "Sir, it is a big thing"))
        XCTAssertTrue(CaptionBreaks.rebreak("and they are the wise ones.", "Now, what about the disbelievers") == ("and they are the wise ones.", "Now, what about the disbelievers"))
        XCTAssertTrue(CaptionBreaks.rebreak("you should understand this very well that Prophet", "Pak al-Salam said that Allah Taala")
            == ("you should understand this very well that Prophet", "Pak al-Salam said that Allah Taala"))
        // Too few words left on either side: as they came.
        XCTAssertTrue(CaptionBreaks.rebreak("and if", "he comes, then") == ("and if", "he comes, then"))
        // The start of a sentence the line before ends on opens the new line.
        XCTAssertTrue(CaptionBreaks.rebreak("make a mockery of it, and would not focus on it. The Quran says", "Ma Rabbim min dhikrin any reminder")
            == ("make a mockery of it, and would not focus on it.", "The Quran says Ma Rabbim min dhikrin any reminder"))
        XCTAssertTrue(CaptionBreaks.rebreak("and he went to see Dr. Ahmad about", "his health, as he was ill")
            == ("and he went to see Dr. Ahmad about his health,", "as he was ill"))
        // A short sentence the caption starts with is as likely to open what follows.
        XCTAssertTrue(CaptionBreaks.rebreak("with desire, those who follow the desire", "believe this. That God is walking on the path")
            == ("with desire, those who follow the desire", "believe this. That God is walking on the path"))
        XCTAssertTrue(CaptionBreaks.rebreak("some would ignore it and would not", "listen. Then they would go home")
            == ("some would ignore it and would not listen.", "Then they would go home"))
        XCTAssertTrue(CaptionBreaks.rebreak("and His Messenger were being spoken There were hypocrites who would ignore", "it, make a mockery of it, and would not")
            == ("and His Messenger were being spoken There were hypocrites who would ignore it,", "make a mockery of it, and would not"))
        // A single word ("So,", "Now,") opens what follows.
        XCTAssertTrue(CaptionBreaks.rebreak("whom Allah has guided and they are the wise ones", "So, MashaAllah, when you come to Friday sermons")
            == ("whom Allah has guided and they are the wise ones", "So, MashaAllah, when you come to Friday sermons"))
        // Hindustani: a verb the line before's clause ends on, and a clause still to finish.
        XCTAssertTrue(CaptionBreaks.rebreak("kyunki pani aankh ko thanda karta hai yaad", "rakhen Agar AAP khade Hain toh baith jayen")
            == ("kyunki pani aankh ko thanda karta hai yaad rakhen", "Agar AAP khade Hain toh baith jayen"))
        XCTAssertTrue(CaptionBreaks.rebreak("number do apne zindagi ke doosre pahluon Mein bhee", "nazm U jabt kayam kar sakta hai. Number teen apne aamaal")
            == ("number do apne zindagi ke doosre pahluon Mein bhee nazm U jabt kayam kar sakta hai.", "Number teen apne aamaal"))
        XCTAssertTrue(CaptionBreaks.rebreak("aur unhone kaha ki", "Ho sakta hai ki woh aaye") == ("aur unhone kaha ki", "Ho sakta hai ki woh aaye"))
        // A caption that's all the end of the clause goes onto the line before whole.
        XCTAssertTrue(CaptionBreaks.rebreak("number do apne zindagi ke doosre pahluon Mein bhee", "nazm U jabt kayam kar sakta hai.")
            == ("number do apne zindagi ke doosre pahluon Mein bhee nazm U jabt kayam kar sakta hai.", ""))
        XCTAssertTrue(CaptionBreaks.rebreak("kyunki pani aankh ko thanda karta hai yaad", "rakhen") == ("kyunki pani aankh ko thanda karta hai yaad rakhen", ""))
        XCTAssertTrue(CaptionBreaks.rebreak("those who follow the desire", "believe this.") == ("those who follow the desire", "believe this."))
        // One or two words after the clause's full stop start the new line.
        XCTAssertTrue(CaptionBreaks.rebreak("number do apne zindagi ke doosre pahluon Mein bhee", "nazm U jabt kayam kar sakta hai. Number")
            == ("number do apne zindagi ke doosre pahluon Mein bhee nazm U jabt kayam kar sakta hai.", "Number"))
        // A title cut by a machine's full stop is put back together on the new line.
        XCTAssertTrue(CaptionBreaks.rebreak("gussa aaye to wazu kare aur sabr ikhtiyar kare Nabi.", "Kareem ne farmaya ki jab gussa aaye")
            == ("gussa aaye to wazu kare aur sabr ikhtiyar kare.", "Nabi Kareem ne farmaya ki jab gussa aaye"))
        XCTAssertTrue(CaptionBreaks.rebreak("غصہ آئے تو وضو کرے اور صبر کرے نبی۔", "کریم نے فرمایا کہ")
            == ("غصہ آئے تو وضو کرے اور صبر کرے۔", "نبی کریم نے فرمایا کہ"))
        XCTAssertTrue(CaptionBreaks.rebreak("gussa aaye to wazu kare aur sabr kare Nabi.", "Phir unhone farmaya ki")
            == ("gussa aaye to wazu kare aur sabr kare Nabi.", "Phir unhone farmaya ki"))
        // A caption starting with a word that only follows another finishes the line before.
        XCTAssertTrue(CaptionBreaks.rebreak("Ek lamhe ka gussa Kai dinon Ki sharmindagi ya afsos", "ka sabab ban sakta hai. Islam hamen sikhata hai ki")
            == ("Ek lamhe ka gussa Kai dinon Ki sharmindagi ya afsos ka sabab ban sakta hai.", "Islam hamen sikhata hai ki"))
        // With no full stop (as a machine writes Roman Urdu), the clause ends after its verb.
        XCTAssertTrue(CaptionBreaks.rebreak("Ek lamhe ka gussa Kai dinon Ki sharmindagi ya afsos", "ka sabab ban sakta hai Islam hamen")
            == ("Ek lamhe ka gussa Kai dinon Ki sharmindagi ya afsos ka sabab ban sakta hai", "Islam hamen"))
        XCTAssertTrue(CaptionBreaks.rebreak("Ek lamhe ka gussa Kai dinon Ki sharmindagi ya afsos", "Toh phir hum kya karen. Islam hamen")
            == ("Ek lamhe ka gussa Kai dinon Ki sharmindagi ya afsos", "Toh phir hum kya karen. Islam hamen"))
        // Who did it, with its verb still to come, opens the new line.
        XCTAssertTrue(CaptionBreaks.rebreak("Number teen apne aamaal ki jimmedari Kabul Karen mere bhaiyon aur bahanon kya aapne", "kabhi ye socha hai Ki Jo kuchh AAP karte Hain")
            == ("Number teen apne aamaal ki jimmedari Kabul Karen mere bhaiyon aur bahanon", "kya aapne kabhi ye socha hai Ki Jo kuchh AAP karte Hain"))
        // "Agar phir" | "bhi…": both open the clause that follows.
        XCTAssertTrue(CaptionBreaks.rebreak("Agar AAP khade Hain toh baith jayen Agar phir", "bhi gussa Kam na ho toh let jayen")
            == ("Agar AAP khade Hain toh baith jayen", "Agar phir bhi gussa Kam na ho toh let jayen"))
        XCTAssertEqual(CaptionBreaks.openEnd("ہم مسجد گئے اور"), 1)
        XCTAssertEqual(CaptionBreaks.openEnd("I was still going to classes at Reed College at"), 1)
        XCTAssertTrue(CaptionBreaks.opensTurn("Are you Pakistani?"))
        XCTAssertTrue(CaptionBreaks.opensTurn("Yes, I am."))
        XCTAssertFalse(CaptionBreaks.opensTurn("are you sure"))
        XCTAssertFalse(CaptionBreaks.opensTurn("I'm from Pakistan"))
        XCTAssertEqual(CaptionBreaks.openEnd("that's what it is"), 0)
    }

    func testAWordShownAgainWhereACaptionWrapsIsLeftOut() {
        XCTAssertEqual(CaptionBreaks.withoutRepeat(of: "Then what does the Quran say next: \"Ulaika", in: "Ulaika hadahumullah wa ulaika"),
                       "hadahumullah wa ulaika")
        XCTAssertEqual(CaptionBreaks.withoutRepeat(of: "and the people of the", in: "of the book said"), "book said")
        // Nothing repeated, or the whole of it: as it came.
        XCTAssertEqual(CaptionBreaks.withoutRepeat(of: "so today we are", in: "going to talk"), "going to talk")
        XCTAssertEqual(CaptionBreaks.withoutRepeat(of: "he said no", in: "no"), "no")
    }

    func testAFutureVerbFinishesTheLineBefore() {
        // "…sau din ke pachtawe se" | "Bach jayenge…": the verb ends the line before's sentence.
        let moved = CaptionBreaks.rebreak("Gusse ke ek lamhe mein sabr karne wale sau din ke pachtawe se", "Bach jayenge aur log unki izzat karenge")
        XCTAssertEqual(moved.before, "Gusse ke ek lamhe mein sabr karne wale sau din ke pachtawe se Bach jayenge")
        XCTAssertEqual(moved.next, "aur log unki izzat karenge")
        // In Urdu letters, the future's own word too.
        let urdu = CaptionBreaks.rebreak("غصے کے ایک لمحے میں صبر کرنے والے سو دن کے پچھتاوے سے", "بچ جائیں گے اور لوگ ان کی عزت کریں گے")
        XCTAssertEqual(urdu.next, "اور لوگ ان کی عزت کریں گے")
        // After "toh" a whole clause follows: unchanged.
        let then = CaptionBreaks.rebreak("Agar gusse mein sabr kar liya jaye toh", "Bach jayenge sau din ke pachtawe se")
        XCTAssertEqual(then.next, "Bach jayenge sau din ke pachtawe se")
    }

    func testAVerbAndItsHelperFinishTheLineBefore() {
        let moved = CaptionBreaks.rebreak("Nazm o zabt ke bare mein Islam hamen", "sikhata hai ki har kaam waqt par karo")
        XCTAssertEqual(moved.before, "Nazm o zabt ke bare mein Islam hamen sikhata hai")
        XCTAssertEqual(moved.next, "ki har kaam waqt par karo")
        let urdu = CaptionBreaks.rebreak("نظم و ضبط کے بارے میں اسلام ہمیں", "سکھاتا ہے کہ ہر کام وقت پر کرو")
        XCTAssertEqual(urdu.next, "کہ ہر کام وقت پر کرو")
        // English: "delete the" isn't a verb and its helper.
        let english = CaptionBreaks.rebreak("If you want to clean it up you can", "delete the file and start again")
        XCTAssertEqual(english.next, "delete the file and start again")
    }

    func testTheWordAGenitiveBelongsToComesBack() {
        let moved = CaptionBreaks.rebreak("Saza ya izzat ki shakl mein ho ek lamhe ka", "gussa sau din ke afsos ka sabab")
        XCTAssertEqual(moved.before, "Saza ya izzat ki shakl mein ho ek lamhe ka gussa")
        XCTAssertEqual(moved.next, "sau din ke afsos ka sabab")
        // "ki" can be "that": unchanged.
        let that = CaptionBreaks.rebreak("Unhone hamen bataya ki", "woh kal shaam ko aayenge yahan")
        XCTAssertEqual(that.next, "woh kal shaam ko aayenge yahan")
    }

    func testALineHangsOnAnOpenWordOrPostposition() {
        XCTAssertTrue(CaptionBreaks.hangs("Ek lamhe ka"))
        XCTAssertTrue(CaptionBreaks.hangs("I went to the shop and"))
        XCTAssertFalse(CaptionBreaks.hangs("Islam hamen sikhata hai."))
        XCTAssertFalse(CaptionBreaks.hangs("Ek lamhe ka,"))
        XCTAssertFalse(CaptionBreaks.hangs("Islam hamen"))
    }
}
