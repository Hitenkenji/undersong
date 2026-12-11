import XCTest
@testable import UndersongCore

final class TranslationCheckTests: XCTestCase {
    func testUrduInEnglishLettersIsCaught() {
        XCTAssertEqual(TranslationCheck.problem(meaning: "Unke liye sirf chaar ya paanch naare", source: "Only four or five slogans for them",
                                                target: .urdu, hadContext: false), .romanised)
        XCTAssertNil(TranslationCheck.problem(meaning: "ان کے لیے صرف چار یا پانچ نعرے", source: "Only four or five slogans for them",
                                              target: .urdu, hadContext: false))
        XCTAssertNil(TranslationCheck.problem(meaning: "Solo cuatro o cinco lemas", source: "Only four or five slogans",
                                              target: .spanish, hadContext: false))
        // A name alone is the same in any letters.
        XCTAssertNil(TranslationCheck.problem(meaning: "Jannah", source: "Jannah", target: .urdu, hadContext: false))
    }

    func testAParagraphForOneLineIsCaughtOnlyWithContext() {
        let paragraph = String(repeating: "یہ ایک لمبا جملہ ہے جو پچھلی سطروں کا ترجمہ بھی کرتا ہے۔ ", count: 4)
        XCTAssertEqual(TranslationCheck.problem(meaning: paragraph, source: "He said yes", target: .urdu, hadContext: true), .overlong)
        XCTAssertNil(TranslationCheck.problem(meaning: paragraph, source: "He said yes", target: .urdu, hadContext: false))
        XCTAssertNil(TranslationCheck.problem(meaning: "اس نے ہاں کہا", source: "He said yes", target: .urdu, hadContext: true))
    }

    func testKnownWordsAreWrittenInTheTargetsLetters() {
        XCTAssertEqual(TranslationCheck.inTargetLetters("dil mera", target: .urdu), "دل میرا")
        XCTAssertEqual(TranslationCheck.inTargetLetters("dil mera", target: .hindi), "दिल मेरा")
        XCTAssertNil(TranslationCheck.inTargetLetters("Thursday afternoon traffic reports", target: .urdu))
        XCTAssertNil(TranslationCheck.inTargetLetters("dil mera", target: .arabic))
    }

    func testAMeaningCarryingAnEarlierLinesIsCaught() {
        // From a talk's captions: line 3's meaning said line 0's again, in other words.
        let earlier = [
            (source: "Then what does the Quran say next Ulaika hadahumullah",
             meaning: "پھر قرآن کے اگلے کیا کہتے ہیں، اُلاِکَ ہَدَہُمُ اللہُ…"),
            (source: "the Quran says that such people receive guidance and they are the wise ones Now, what about",
             meaning: "اب یہ قرآن کیا فرماتا ہے کہ ایسے لوگ ہدایت یافتہ ہیں اور وہ سمجھدار ہیں۔ اب کفار کے بارے میں بتلائیے"),
        ]
        XCTAssertEqual(TranslationCheck.repeatsEarlier(
            meaning: "تو قرآن کے اگلے الفاظ ہیں، اُلاِکَ ہَدَہُمُ اللہُ… یہ وہ لوگ ہیں جنہیں اللہ نے ہدایت دی ہے اور یہی سمجھدار ہیں۔ تو",
            source: "has guided and they are the wise ones So, MashaAllah, when you come to Friday", earlier: earlier), 0)
        // Its own meaning only: kept.
        XCTAssertNil(TranslationCheck.repeatsEarlier(
            meaning: "جنہیں اللہ نے ہدایت دی ہے اور یہی عقل والے ہیں۔ تو ماشاءاللہ، جب آپ جمعہ کو آتے ہیں",
            source: "has guided and they are the wise ones So, MashaAllah, when you come to Friday", earlier: earlier))
        // A line that says the earlier one's words again rightly means the same.
        XCTAssertNil(TranslationCheck.repeatsEarlier(
            meaning: "پھر قرآن کے اگلے کیا کہتے ہیں، سنو",
            source: "Then what does the Quran say next, listen", earlier: earlier))
        // Unrelated lines in the same language share little.
        XCTAssertNil(TranslationCheck.repeatsEarlier(
            meaning: "کچھ لوگ قالین کے ساتھ کھیلتے ہیں، یا اگر مسجد میں چٹائیاں ہوتی ہیں، تو وہ اس کے دھاگے کھینچتے ہیں",
            source: "phones, some play with the carpet, or if there are mats in the mosque, they", earlier: [
                (source: "listen to it while playing around Even today, what happens? A lecture is going on",
                 meaning: "آج بھی جو ہوتا ہے، کوئی تقریر ہو رہی ہوتی ہے، لوگ اپنے فون میں مشغول ہوتے ہیں"),
            ]))
        XCTAssertNil(TranslationCheck.repeatsEarlier(meaning: "Sí, claro que sí, mañana vamos", source: "Yes, of course, we go tomorrow",
                                                     earlier: [(source: "Yes.", meaning: "Sí.")]))
    }

    func testAMeaningThatLeavesMostOfItsLineOutIsCaught() {
        let line = "from their Lord comes to them, they listen to it while playing around Even today, what happens?"
        XCTAssertEqual(TranslationCheck.problem(meaning: "آج بھی کیا ہوتا ہے؟", source: line, target: .urdu, hadContext: true), .tooShort)
        XCTAssertNil(TranslationCheck.problem(meaning: "ان کے رب کی طرف سے جو بھی نصیحت ان کے پاس آتی ہے، وہ اسے کھیلتے ہوئے سنتے ہیں۔ آج بھی کیا ہوتا ہے؟",
                                              source: line, target: .urdu, hadContext: true))
        // Chinese says it in a few characters; a short line can rightly come back short.
        XCTAssertNil(TranslationCheck.problem(meaning: "今天也一样，会发生什么？他们边玩边听。", source: line, target: .chinese, hadContext: false))
        XCTAssertNil(TranslationCheck.problem(meaning: "نعم", source: "Yes, yes, yes, of course", target: .arabic, hadContext: false))
        // A few long words for a long line: its letters pass, its words don't.
        let long = "aur woh log har jummah ko masjid mein ikatthe hote the aur khutbah sun kar phir apne ghar chale jaate"
        XCTAssertEqual(TranslationCheck.problem(meaning: "Congregations gathered weekly, listening attentively afterwards.", source: long, target: .english, hadContext: false), .tooShort)
        XCTAssertNil(TranslationCheck.problem(meaning: "And those people would gather in the mosque every Friday, listen to the sermon and then go home.",
                                              source: long, target: .english, hadContext: false))
    }

    func testAMeaningThatDropsWhatTheLineSaidFirstIsCaught() {
        let earlier = "اس کا مذاق اڑائیں گے اور اس پر توجہ نہیں دیں گے۔ قرآن کہتا ہے: \"ما"
        XCTAssertTrue(TranslationCheck.dropsEarlier(meaning: "قرآن کہتا ہے: میرے رب میں یاد سے محروم ہوں", earlier: earlier))
        XCTAssertTrue(TranslationCheck.dropsEarlier(meaning: "اللہ تعالیٰ نے فرمایا: میرے ذکر سے، میرے ذکروں سے، میرے پیغام سے کتنے دور ہو گئے", earlier: earlier))
        XCTAssertFalse(TranslationCheck.dropsEarlier(meaning: "اس کا مذاق اڑائیں گے اور اس پر توجہ نہیں دیں گے۔ قرآن کہتا ہے: ان کے پاس کوئی نصیحت نہیں آتی",
                                                     earlier: earlier))
        XCTAssertFalse(TranslationCheck.dropsEarlier(meaning: "اب بھی ایک وعظ جاری ہے، لوگ اپنے فون میں مشغول ہیں، کچھ لوگ قالین کے ساتھ کھیل رہے ہیں",
                                                     earlier: "ایک لیکچر ہو رہا ہے، لوگ اپنے فون پر مشغول ہیں، کچھ لوگ قالین کے ساتھ کھیل رہے ہیں،"))
        // Too little to go by.
        XCTAssertFalse(TranslationCheck.dropsEarlier(meaning: "Something else", earlier: "Yes, of course"))
    }

    func testALineComesApartIntoSentencesOrHalves() {
        XCTAssertEqual(TranslationCheck.pieces(of: "make a mockery of it, and would not focus on it. The Quran says: \"Ma Rabbim min dhikrin any reminder"),
                       ["make a mockery of it, and would not focus on it.", "The Quran says: \"Ma Rabbim min dhikrin any reminder"])
        XCTAssertEqual(TranslationCheck.pieces(of: "from their Lord comes to them, they listen to it while playing around Even today, what happens?"),
                       ["from their Lord comes to them,", "they listen to it while playing around Even today, what happens?"])
        XCTAssertEqual(TranslationCheck.pieces(of: "Yes. He said that we should go now. Okay."), ["Yes. He said that we should go now. Okay."])
        XCTAssertEqual(TranslationCheck.pieces(of: "He said so"), ["He said so"])
    }

    func testAWordInAnotherScriptIsCaught() {
        let source = "focus and try to act upon it; because the Quran says that such people receive"
        let meaning = "قران کہتا ہے کہ ایسے لوگ нагر انعام پاتے ہیں"
        XCTAssertEqual(TranslationCheck.problem(meaning: meaning, source: source, target: .urdu, hadContext: false), .strayScript)
        XCTAssertEqual(TranslationCheck.withoutStrayWords(meaning, source: source, target: .urdu), "قران کہتا ہے کہ ایسے لوگ انعام پاتے ہیں")
        // A name, a reference, ﷺ and the line's own script are all at home.
        XCTAssertNil(TranslationCheck.problem(meaning: "نبی ﷺ نے TED پر کہا (Quran 39:18)", source: "The Prophet ﷺ said on TED (Quran 39:18)", target: .urdu, hadContext: false))
        // English the line doesn't have, in a meaning in Urdu letters.
        let khateeb = "he has a good relationship with a wise Khateeb like me, then still he will say"
        XCTAssertEqual(TranslationCheck.problem(meaning: "اگر ان کا کسی Daniels خاتب جیسے مجھ سے اچھا رشتہ ہے", source: khateeb, target: .urdu, hadContext: false), .strayScript)
        XCTAssertNil(TranslationCheck.problem(meaning: "جمعہ کے خطبے (sermon) میں فون", source: "when you come to Friday sermons with phones", target: .urdu, hadContext: false))
        XCTAssertNil(TranslationCheck.problem(meaning: "Daniels was here", source: "Daniels yahan tha", target: .english, hadContext: false))
        // Inside a word, and letters of a script none of the languages is written in.
        XCTAssertEqual(TranslationCheck.problem(meaning: "وہ اسے کھیلtamashi کرتے ہوئے سنتے ہیں", source: "they listen to it while playing around",
                                                target: .urdu, hadContext: false), .strayScript)
        XCTAssertEqual(TranslationCheck.problem(meaning: "میرے بھائیو اور بہโนں", source: "Mere bhaiyon aur behnon", target: .urdu, hadContext: false), .strayScript)
        XCTAssertNil(TranslationCheck.problem(meaning: "Oʻzbekcha gapiring", source: "Speak Uzbek", target: .uzbek, hadContext: false))
        XCTAssertNil(TranslationCheck.problem(meaning: "He said नमस्ते to them", source: "उसने उनसे नमस्ते कहा", target: .english, hadContext: false))
        XCTAssertEqual(TranslationCheck.problem(meaning: "He said 你好 to them", source: "Unse kaha salam", target: .english, hadContext: false), .strayScript)
        XCTAssertNil(TranslationCheck.problem(meaning: "Мен сени севаман", source: "I love you", target: .uzbek, hadContext: false))
    }
}
