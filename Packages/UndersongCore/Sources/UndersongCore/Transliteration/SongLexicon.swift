import Foundation

/// Fan-standard spellings of the words that come up most in Urdu, Farsi and Arabic songs.
/// Keys are normalised with `ArabicScriptRomanizer.lexiconKey` when the table is built,
/// so either letter variant (ي/ی, ك/ک, ه/ہ) finds the entry.
///
/// This is the seed list. The plan's model pass and community corrections extend it.
enum SongLexicon {
    static func lookup(_ key: String, language: SongLanguage) -> String? {
        switch language {
        case .urdu: urdu[key]
        case .persian: persian[key]
        case .arabic: arabic[key]
        default: nil
        }
    }

    private static func build(_ pairs: KeyValuePairs<String, String>, _ language: SongLanguage) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in pairs { out[ArabicScriptRomanizer.lexiconKey(k, language: language)] = v }
        return out
    }

    /// Raw spellings, kept for the Hindi ↔ Urdu script switch.
    static let urduPairs: KeyValuePairs<String, String> = [
        "دل": "dil", "محبت": "mohabbat", "عشق": "ishq", "پیار": "pyaar", "زندگی": "zindagi",
        "یار": "yaar", "جان": "jaan", "دنیا": "duniya", "میں": "main", "تم": "tum", "تو": "tu",
        "ہم": "hum", "ہے": "hai", "ہیں": "hain", "ہوں": "hoon", "ہو": "ho", "کا": "ka", "کی": "ki",
        "کے": "ke", "کو": "ko", "سے": "se", "نہ": "na", "نہیں": "nahin", "بھی": "bhi", "کیا": "kya",
        "کہ": "ke", "اور": "aur", "یہ": "ye", "وہ": "woh", "میرا": "mera", "میری": "meri",
        "میرے": "mere", "تیرا": "tera", "تیری": "teri", "تیرے": "tere", "آنکھیں": "aankhen",
        "آنکھوں": "aankhon", "آنسو": "aansoo", "رات": "raat", "دن": "din", "خواب": "khwaab",
        "یاد": "yaad", "درد": "dard", "دیوانہ": "deewana", "دیوانی": "deewani", "سنو": "suno",
        "صنم": "sanam", "خدا": "khuda", "اللہ": "Allah", "رب": "Rabb", "ساتھ": "saath",
        "بن": "bin", "بنا": "bina", "جب": "jab", "تب": "tab", "اب": "ab", "کب": "kab",
        "کبھی": "kabhi", "ہمیشہ": "hamesha", "چاند": "chaand", "دلبر": "dilbar", "ماہی": "maahi",
        "سجنا": "sajna", "تھا": "tha", "تھی": "thi", "تھے": "the", "گا": "ga", "گی": "gi",
        "جا": "ja", "آ": "aa", "کر": "kar", "دے": "de", "لے": "le", "ملے": "mile", "پل": "pal",
        "لمحہ": "lamha", "عاشق": "aashiq", "حسن": "husn", "نظر": "nazar", "چہرہ": "chehra",
        "ہوا": "hawa", "بارش": "baarish", "قسم": "qasam", "وفا": "wafa", "بے": "be",
        "جدائی": "judaai", "تنہا": "tanha", "تنہائی": "tanhaai", "مجھے": "mujhe", "تجھے": "tujhe",
        "مجھ": "mujh", "تجھ": "tujh", "اپنا": "apna", "اپنی": "apni", "اپنے": "apne", "سب": "sab",
        "کچھ": "kuch", "کوئی": "koi", "ایک": "ek", "پھر": "phir", "یہاں": "yahan", "وہاں": "wahan",
        "ابھی": "abhi", "دھڑکن": "dhadkan", "ساجن": "saajan", "مولا": "maula", "علی": "Ali",
        "ہجر": "hijr", "وصل": "wasl", "غم": "gham", "خوشی": "khushi", "شام": "shaam",
        "صبح": "subah", "سفر": "safar", "منزل": "manzil", "راہ": "raah", "دیکھ": "dekh",
        "دیکھا": "dekha", "دیکھو": "dekho", "چلے": "chale", "چل": "chal", "آج": "aaj", "کل": "kal",
        "ہر": "har", "جو": "jo", "سا": "sa", "سی": "si", "پہ": "pe", "پر": "par", "تک": "tak",
        "لیے": "liye", "کیوں": "kyun", "کیسے": "kaise", "جیسے": "jaise", "ویسے": "waise",
        "دلدار": "dildaar", "سانس": "saans", "روح": "rooh", "خاموش": "khamosh", "نام": "naam",
        "پیا": "piya", "ماں": "maan", "یارا": "yaara", "دلا": "dila", "عشقا": "ishqa",
    ]

    static let urdu: [String: String] = build(urduPairs, .urdu)

    static let persian: [String: String] = build([
        "دل": "del", "عشق": "eshgh", "من": "man", "تو": "to", "ما": "maa", "شما": "shomaa",
        "او": "oo", "جان": "jaan", "یار": "yaar", "دوست": "doost", "دارم": "daaram",
        "عزیزم": "azizam", "عزیز": "aziz", "نگاه": "negaah", "چشم": "cheshm", "چشمات": "cheshmaat",
        "چشمای": "cheshmaaye", "شب": "shab", "روز": "rooz", "قلب": "ghalb", "بی": "bi",
        "تنها": "tanhaa", "تنهایی": "tanhaayi", "دنیا": "donyaa", "زندگی": "zendegi",
        "خدا": "khodaa", "گل": "gol", "ماه": "maah", "باران": "baaraan", "بارون": "baaroon",
        "یاد": "yaad", "رفت": "raft", "رفتی": "rafti", "برو": "boro", "بیا": "biyaa", "با": "baa",
        "که": "ke", "از": "az", "به": "be", "در": "dar", "این": "in", "آن": "aan", "اون": "oon",
        "است": "ast", "هست": "hast", "نیست": "nist", "بود": "bood", "هر": "har", "همه": "hame",
        "عاشق": "aashegh", "عاشقم": "aashegham", "عشقم": "eshgham", "دلم": "delam",
        "گریه": "gerye", "خنده": "khande", "دیوانه": "divaane", "بمون": "bemoon", "کنار": "kenaar",
        "آسمان": "aasemaan", "آسمون": "aasemoon", "چرا": "cheraa", "کجا": "kojaa", "کی": "ki",
        "چی": "chi", "نه": "na", "آره": "aare", "میخوام": "mikhaam", "می‌خوام": "mikhaam",
        "میخواهم": "mikhaaham", "دوستت": "doostet", "دوست دارم": "doostet daaram", "قشنگ": "ghashang",
        "خوشگل": "khoshgel", "مهربون": "mehraboon", "خونه": "khoone", "دریا": "daryaa",
        "امشب": "emshab", "فردا": "fardaa", "دیروز": "diruz", "هنوز": "hanooz", "دیگه": "dige",
        "باشه": "baashe", "باش": "baash", "بمان": "bemaan", "صدا": "sedaa", "صدای": "sedaaye",
        "عمر": "omr", "دلتنگ": "deltang", "دلتنگی": "deltangi", "نفس": "nafas", "رویا": "royaa",
    ], .persian)

    static let arabic: [String: String] = build([
        "حبيبي": "habibi", "حبيبتي": "habibti", "قلبي": "qalbi", "قلب": "qalb", "حب": "hubb",
        "الحب": "al-hubb", "يا": "ya", "انا": "ana", "أنا": "ana", "انت": "enta", "إنت": "enta",
        "انتي": "enti", "عيني": "aini", "عيوني": "ayouni", "عيونك": "ayounak", "روحي": "rouhi",
        "حياتي": "hayati", "ليل": "leil", "الليل": "el-leil", "ليلة": "leila", "قمر": "qamar",
        "نور": "nour", "والله": "wallah", "الله": "Allah", "بحبك": "bahebak", "احبك": "ahebak",
        "أحبك": "ahebak", "عمري": "omri", "دنيا": "donya", "الدنيا": "el-donya", "حلو": "helw",
        "حلوة": "helwa", "هوى": "hawa", "شوق": "shawq", "ليه": "leih", "مش": "mesh", "في": "fi",
        "من": "min", "على": "ala", "مع": "maa", "كل": "kol", "اليوم": "el-yom", "بكرة": "bokra",
        "وين": "wein", "فين": "fein", "غرام": "gharam", "سلام": "salam", "ما": "ma", "لا": "la",
        "هو": "huwa", "هي": "hiya", "احنا": "ehna", "نحن": "nahnu", "كان": "kan", "قلبك": "albak",
        "عيون": "oyoun", "زمان": "zaman", "بعيد": "baeed", "قريب": "qareeb", "وحشتني": "wahashtini",
        "حبيب": "habib", "يا حبيبي": "ya habibi", "يالا": "yalla", "يلا": "yalla", "ليالي": "layali",
        "سهر": "sahar", "دموع": "domou", "نار": "nar", "بحر": "bahr", "سما": "sama", "ورد": "ward",
        "شمس": "shams", "الشمس": "ash-shams", "عشق": "eshq", "هواك": "hawak", "معاك": "maak",
        "عليك": "aleik", "بيك": "bik", "ليك": "lik", "اه": "ah", "آه": "ah", "اني": "inni",
    ], .arabic)
}
