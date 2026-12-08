import Foundation

/// Names and phrases a talk on the deen uses, spelled as they should be. Speech recognition
/// that has never seen them hears "Nabi alaihis salaam" as a name ("Aslam") and a
/// translator then guesses: given as a prompt, they're written as said.
public enum IslamicVocabulary {
    /// The phrases in the language's own script, as a prompt for the speech recogniser.
    public static func prompt(for language: SongLanguage) -> String? {
        switch language {
        case .urdu:
            "اللہ تعالیٰ، نبی کریم صلی اللہ علیہ وسلم، رسول اللہ، علیہ السلام، رضی اللہ عنہ، رحمۃ اللہ علیہ، قرآن مجید، حدیث، صحابہ کرام، سبحان اللہ، الحمدللہ، ان شاء اللہ، ماشاء اللہ، استغفراللہ، نماز، روزہ، زکوٰۃ، حج، جنت، جہنم، آخرت، قیامت، ایمان، تقویٰ، توبہ، دعا، ذکر، سنت، فرض، حلال، حرام، شریعت، امت، گناہ، ثواب"
        case .hindi:
            "अल्लाह तआला, नबी करीम सल्लल्लाहु अलैहि वसल्लम, रसूलुल्लाह, अलैहिस्सलाम, रज़ियल्लाहु अन्हु, क़ुरआन, हदीस, सहाबा, सुब्हानअल्लाह, अल्हम्दुलिल्लाह, इंशा अल्लाह, माशा अल्लाह, अस्तग़फ़िरुल्लाह, नमाज़, रोज़ा, ज़कात, हज, जन्नत, जहन्नम, आख़िरत, क़यामत, ईमान, तक़वा, तौबा, दुआ, ज़िक्र, सुन्नत, फ़र्ज़, हलाल, हराम, शरीअत, उम्मत, गुनाह, सवाब"
        case .arabic:
            "الله سبحانه وتعالى، النبي صلى الله عليه وسلم، رسول الله، عليه السلام، رضي الله عنه، رحمه الله، القرآن الكريم، الحديث، الصحابة، سبحان الله، الحمد لله، إن شاء الله، ما شاء الله، أستغفر الله، الصلاة، الصيام، الزكاة، الحج، الجنة، النار، الآخرة، القيامة، الإيمان، التقوى، التوبة، الدعاء، الذكر، السنة، الفرض، الحلال، الحرام، الشريعة، الأمة"
        case .english:
            "Allah, the Prophet Muhammad, sallallahu alayhi wa sallam, alayhis salam, radiallahu anhu, rahimahullah, the Quran, hadith, the Sahaba, SubhanAllah, Alhamdulillah, InshaAllah, MashaAllah, Astaghfirullah, salah, sawm, zakat, Hajj, Jannah, Jahannam, the akhirah, Qiyamah, iman, taqwa, tawbah, dua, dhikr, sunnah, fard, halal, haram, shariah, the ummah"
        default:
            nil
        }
    }

    /// Words that only a talk on the deen (or a recitation) is likely to use, in the
    /// scripts the talks are heard in.
    private static let markers: Set<String> = Set([
        "اللہ", "الله", "نبی", "النبي", "رسول", "قرآن", "القرآن", "حدیث", "الحديث", "صحابہ", "نماز", "الصلاة", "جنت", "الجنة", "ایمان", "سبحان", "الحمدللہ",
        "अल्लाह", "नबी", "रसूल", "क़ुरआन", "कुरान", "हदीस", "नमाज़", "नमाज", "जन्नत", "ईमान",
        "allah", "prophet", "quran", "hadith", "nabi", "rasool", "rasul", "sahaba", "salah", "namaz", "jannah", "iman",
    ].flatMap { TextNormalizer.tokens($0) })

    /// Phrases in Urdu or Arabic letters and how they're usually written in English letters.
    private static let phrases: [(arabic: String, latin: String)] = [
        ("صلی اللہ علیہ وآلہ وسلم", "sallallahu alaihi wa aalihi wasallam"),
        ("صلی اللہ علیہ وسلم", "sallallahu alaihi wasallam"), ("صلی اللہ علیہ و سلم", "sallallahu alaihi wasallam"),
        ("صلى الله عليه وسلم", "sallallahu alaihi wasallam"),
        ("لا الہ الا اللہ", "la ilaha illallah"), ("لا إله إلا الله", "la ilaha illallah"),
        ("رضی اللہ عنہا", "radiallahu anha"), ("رضی اللہ عنہم", "radiallahu anhum"), ("رضی اللہ عنہ", "radiallahu anhu"),
        ("رضي الله عنه", "radiallahu anhu"), ("رحمۃ اللہ علیہ", "rahmatullahi alaih"), ("رحمہ اللہ", "rahimahullah"),
        ("علیہ السلام", "alaihis salaam"), ("عليه السلام", "alaihis salaam"), ("علیہم السلام", "alaihimus salaam"),
        ("اللہ تعالیٰ", "Allah Ta'ala"), ("اللہ تعالی", "Allah Ta'ala"), ("الله تعالى", "Allah Ta'ala"),
        ("سبحان اللہ", "SubhanAllah"), ("سبحان الله", "SubhanAllah"), ("الحمد للہ", "Alhamdulillah"), ("الحمد لله", "Alhamdulillah"),
        ("ان شاء اللہ", "InshaAllah"), ("إن شاء الله", "InshaAllah"), ("ما شاء اللہ", "MashaAllah"), ("ما شاء الله", "MashaAllah"),
        ("استغفر اللہ", "Astaghfirullah"), ("جزاک اللہ", "JazakAllah"), ("اللہ اکبر", "Allahu Akbar"), ("الله أكبر", "Allahu Akbar"),
        ("بسم اللہ", "Bismillah"), ("بسم الله", "Bismillah"), ("رسول اللہ", "Rasoolullah"), ("رسول الله", "Rasoolullah"),
        ("الحمدللہ", "Alhamdulillah"), ("انشاءاللہ", "InshaAllah"), ("ماشاءاللہ", "MashaAllah"), ("استغفراللہ", "Astaghfirullah"),
        ("بسم اللہ الرحمن الرحیم", "Bismillahir Rahmanir Raheem"), ("بسم الله الرحمن الرحيم", "Bismillahir Rahmanir Raheem"),
        ("اعوذ باللہ من الشیطان الرجیم", "A'udhu billahi minash shaitanir rajeem"),
        ("أعوذ بالله من الشيطان الرجيم", "A'udhu billahi minash shaitanir rajeem"),
        ("السلام علیکم ورحمۃ اللہ وبرکاتہ", "assalamu alaikum wa rahmatullahi wa barakatuh"),
        ("السلام علیکم", "assalamu alaikum"), ("السلام عليكم", "assalamu alaikum"), ("وعلیکم السلام", "wa alaikum assalam"),
        ("لا حول ولا قوۃ الا باللہ", "la hawla wa la quwwata illa billah"), ("صدق اللہ العظیم", "sadaqallahul azeem"),
        // What a clip cut off "sallallahu" leaves: still the honorific, not a sentence of its own.
        ("اللہ علیہ وسلم", "sallallahu alaihi wasallam"), ("الله عليه وسلم", "sallallahu alaihi wasallam"),
        ("اللہ", "Allah"), ("الله", "Allah"), ("نبی", "Nabi"), ("قرآن", "Quran"), ("حدیث", "Hadith"), ("صحابہ", "Sahaba"),
        ("حضور", "Huzoor"), ("حضرت", "Hazrat"), ("جنت", "Jannat"), ("جہنم", "Jahannam"), ("آخرت", "Aakhirat"), ("قیامت", "Qayamat"),
    ]

    /// The phrases word by word, folded the way the heard words are, longest first.
    private static let phraseKeys: [(words: [String], latin: String)] = phrases
        .map { (TextNormalizer.tokens($0.arabic), $0.latin) }
        .filter { !$0.0.isEmpty }
        .sorted { $0.0.count > $1.0.count }

    /// A phrase of the deen starting at `index` in these words: how many words it takes and
    /// how it's written in English letters.
    public static func phrase(at index: Int, in words: [String]) -> (words: Int, latin: String)? {
        guard words.indices.contains(index) else { return nil }
        let tokens = words[index...].prefix(6).map { TextNormalizer.tokens($0).joined() }
        for candidate in phraseKeys where candidate.words.count <= tokens.count {
            if Array(tokens.prefix(candidate.words.count)) == candidate.words { return (candidate.words.count, candidate.latin) }
        }
        return nil
    }

    /// Whether a clip boundary cut a phrase of the deen in two: `before` ends with its first
    /// words and `after` starts with the rest ("…نبی صلی" | "اللہ علیہ وسلم نے…"). The two
    /// halves then belong in one line, or the second reads as a sentence of its own.
    public static func cutsPhrase(_ before: String, _ after: String) -> Bool {
        let tail = Array(TextNormalizer.tokens(before).suffix(5)), head = Array(TextNormalizer.tokens(after).prefix(5))
        guard !tail.isEmpty, !head.isEmpty else { return false }
        for candidate in phraseKeys where candidate.words.count >= 2 {
            for split in 1..<candidate.words.count {
                let first = Array(candidate.words[..<split]), rest = Array(candidate.words[split...])
                if tail.count >= first.count, head.count >= rest.count,
                   Array(tail.suffix(first.count)) == first, Array(head.prefix(rest.count)) == rest { return true }
            }
        }
        return false
    }

    /// The second half of an honorific, which follows a name: a clip starting with one
    /// continues the sentence before it ("اللہ علیہ وسلم نے اقرار کیا" after "…نبی").
    private static let continuations: [[String]] = [
        "اللہ علیہ وسلم", "علیہ وسلم", "علیہ وآلہ وسلم", "وسلم", "علیہ السلام", "علیہم السلام", "علیہا السلام",
        "اللہ عنہ", "اللہ عنہا", "اللہ عنہم", "عنہ", "عنہا", "عنہم", "تعالیٰ", "رحمۃ اللہ علیہ",
        "الله عليه وسلم", "عليه السلام", "الله عنه", "تعالى",
    ].map(TextNormalizer.tokens)

    /// Whether `text` starts with the second half of an honorific.
    public static func continuesHonorific(_ text: String) -> Bool {
        let head = TextNormalizer.tokens(text).prefix(4)
        return continuations.contains { !$0.isEmpty && head.starts(with: $0) }
    }

    /// Whether these words sound like a talk on the deen.
    public static func isReligious(_ text: String) -> Bool {
        TextNormalizer.tokens(text).contains { markers.contains($0) }
    }
}
