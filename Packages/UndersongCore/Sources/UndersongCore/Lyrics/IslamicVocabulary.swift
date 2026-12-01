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

    /// Whether these words sound like a talk on the deen.
    public static func isReligious(_ text: String) -> Bool {
        TextNormalizer.tokens(text).contains { markers.contains($0) }
    }
}
