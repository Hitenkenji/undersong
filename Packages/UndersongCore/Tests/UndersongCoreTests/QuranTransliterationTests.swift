import XCTest
@testable import UndersongCore

final class QuranTransliterationTests: XCTestCase {
    /// (surah:ayah, the Uthmani text, how it reads in Latin letters)
    static let ayahs: [(String, String, String)] = [
        ("1:1", "بِسۡمِ ٱللَّهِ ٱلرَّحۡمَٰنِ ٱلرَّحِيمِ", "Bismillahir-rahmaanir-raheem"),
        ("1:2", "ٱلۡحَمۡدُ لِلَّهِ رَبِّ ٱلۡعَٰلَمِينَ", "Al-hamdu lillahi rabbil-'aalameen"),
        ("1:5", "إِيَّاكَ نَعۡبُدُ وَإِيَّاكَ نَسۡتَعِينُ", "Iyyaaka na'budu wa'iyyaaka nasta'een"),
        ("1:7", "صِرَٰطَ ٱلَّذِينَ أَنۡعَمۡتَ عَلَيۡهِمۡ غَيۡرِ ٱلۡمَغۡضُوبِ عَلَيۡهِمۡ وَلَا ٱلضَّآلِّينَ", "Siraatal-ladheena an'amta 'alayhim ghayril-maghdoobi 'alayhim walad-daalleen"),
        ("2:1", "الٓمٓ", "Alif-Laam-Meem"),
        ("2:2", "ذَٰلِكَ ٱلۡكِتَٰبُ لَا رَيۡبَۛ فِيهِۛ هُدࣰى لِّلۡمُتَّقِينَ", "Dhaalikal-kitaabu laa rayba feehi hudan lilmuttaqeen"),
        ("2:5", "أُوْلَٰٓئِكَ عَلَىٰ هُدࣰى مِّن رَّبِّهِمۡۖ وَأُوْلَٰٓئِكَ هُمُ ٱلۡمُفۡلِحُونَ", "Ulaa'ika 'alaa hudan min rabbihim wa'ulaa'ika humul-muflihoon"),
        ("2:10", "فِي قُلُوبِهِم مَّرَضࣱ فَزَادَهُمُ ٱللَّهُ مَرَضࣰاۖ وَلَهُمۡ عَذَابٌ أَلِيمُۢ بِمَا كَانُواْ يَكۡذِبُونَ", "Fee quloobihim maradun fazaadahumullahu maradan walahum 'adhaabun aleemun bimaa kaanoo yakdhiboon"),
        ("19:1", "كٓهيعٓصٓ", "Kaaf-Haa-Yaa-'Ayn-Saad"),
        ("21:88", "فَٱسۡتَجَبۡنَا لَهُۥ وَنَجَّيۡنَٰهُ مِنَ ٱلۡغَمِّۚ وَكَذَٰلِكَ نُـۨجِي ٱلۡمُؤۡمِنِينَ", "Fastajabnaa lahoo wanajjaynaahu minal-ghamm, wakadhaalika nunjil-mu'mineen"),
        ("36:6", "لِتُنذِرَ قَوۡمࣰا مَّآ أُنذِرَ ءَابَآؤُهُمۡ فَهُمۡ غَٰفِلُونَ", "Litundhira qawman maa undhira aabaa'uhum fahum ghaafiloon"),
        ("42:2", "عٓسٓقٓ", "'Ayn-Seen-Qaaf"),
        ("55:13", "فَبِأَيِّ ءَالَآءِ رَبِّكُمَا تُكَذِّبَانِ", "Fabi'ayyi aalaa'i rabbikumaa tukadhdhibaan"),
        ("87:1", "سَبِّحِ ٱسۡمَ رَبِّكَ ٱلۡأَعۡلَى", "Sabbihisma rabbikal-a'laa"),
        ("87:5", "فَجَعَلَهُۥ غُثَآءً أَحۡوَىٰ", "Faja'alahoo ghuthaa'an ahwaa"),
        ("87:7", "إِلَّا مَا شَآءَ ٱللَّهُۚ إِنَّهُۥ يَعۡلَمُ ٱلۡجَهۡرَ وَمَا يَخۡفَىٰ", "Illaa maa shaa'allah, innahoo ya'lamul-jahra wamaa yakhfaa"),
        ("87:9", "فَذَكِّرۡ إِن نَّفَعَتِ ٱلذِّكۡرَىٰ", "Fadhakkir in nafa'atidh-dhikraa"),
        ("87:12", "ٱلَّذِي يَصۡلَى ٱلنَّارَ ٱلۡكُبۡرَىٰ", "Alladhee yaslan-naaral-kubraa"),
        ("87:17", "وَٱلۡأٓخِرَةُ خَيۡرࣱ وَأَبۡقَىٰٓ", "Wal-aakhiratu khayrun wa'abqaa"),
        ("93:2", "وَٱلَّيۡلِ إِذَا سَجَىٰ", "Wallayli idhaa sajaa"),
        ("96:1", "ٱقۡرَأۡ بِٱسۡمِ رَبِّكَ ٱلَّذِي خَلَقَ", "Iqra' bismi rabbikal-ladhee khalaq"),
        ("103:1", "وَٱلۡعَصۡرِ", "Wal-'asr"),
        ("110:3", "فَسَبِّحۡ بِحَمۡدِ رَبِّكَ وَٱسۡتَغۡفِرۡهُۚ إِنَّهُۥ كَانَ تَوَّابَۢا", "Fasabbih bihamdi rabbika wastaghfirh, innahoo kaana tawwaabaa"),
        ("112:1", "قُلۡ هُوَ ٱللَّهُ أَحَدٌ", "Qul huwallahu ahad"),
        ("114:2", "مَلِكِ ٱلنَّاسِ", "Malikin-naas"),
    ]

    func testReadsAyahsAsRecited() {
        for (place, text, latin) in Self.ayahs {
            let parts = place.split(separator: ":").compactMap { Int($0) }
            XCTAssertEqual(QuranTransliteration.latin(text, surah: parts[0], ayah: parts[1]), latin, place)
        }
    }

    func testOpeningLettersOnlyWhereASurahOpensWithThem() {
        // Qaaf alone is a surah's opening only at 50:1.
        XCTAssertEqual(QuranTransliteration.latin("قٓۚ وَٱلۡقُرۡءَانِ ٱلۡمَجِيدِ", surah: 50, ayah: 1), "Qaaf, wal-qur'aanil-majeed")
        XCTAssertNotEqual(QuranTransliteration.latin("الٓمٓ", surah: 1, ayah: 1), "Alif-Laam-Meem")
    }

    /// The whole Quran, from Capiche's bundled text: every ayah reads in plain Latin letters,
    /// and the reading is the one these rules were checked with, ayah by ayah.
    func testWholeQuran() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Capiche/Resources/Quran/quran-uthmani.txt")
        guard let raw = try? String(contentsOf: file, encoding: .utf8) else { throw XCTSkip("Capiche's Quran text isn't next to the package") }
        var all: [String] = []
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let surah = Int(parts[0]), let ayah = Int(parts[1]) else { continue }
            let latin = QuranTransliteration.latin(String(parts[2]), surah: surah, ayah: ayah)
            XCTAssertTrue(!latin.isEmpty && latin.unicodeScalars.allSatisfy { $0.isASCII }, "\(surah):\(ayah)")
            XCTAssertFalse(latin.contains("--") || latin.contains("  "), "\(surah):\(ayah)")
            all.append(latin)
        }
        XCTAssertEqual(all.count, 6236)
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in all.joined(separator: "\n").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        XCTAssertEqual(String(hash, radix: 16), "e047d2f8b40bfd89")
    }
}
