import Foundation

/// The Quran's Uthmani text (the Madinah mushaf's spelling, in standard Unicode) in Latin
/// letters, as it's recited: words that run together joined ("rabbil-'aalameen"), the
/// article taking on a sun letter ("an-naas"), long vowels as aa, ee and oo, and the last
/// word of an ayah (or before a stop sign) as a reciter stops on it ("al-'aalameen",
/// "ahad"). Written from the text itself, so it needs nothing from the network.
public enum QuranTransliteration {

    /// One ayah. `surah` and `ayah` pick out the letters some surahs open with, which are
    /// read by their names ("Alif-Laam-Meem").
    public static func latin(_ text: String, surah: Int = 0, ayah: Int = 0) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        var pieces: [Piece] = []
        var start = true
        for (index, raw) in words.enumerated() {
            var letters = Self.letters(String(raw))
            let stops = letters.contains { !$0.marks.isDisjoint(with: Mark.pauses) }
            letters = letters.filter { !Letter.dropped.contains($0.base) }
                .map { Letter(base: $0.base, marks: $0.marks.subtracting(Mark.pauses).subtracting(Mark.otherStops)) }
            guard !letters.isEmpty else { continue }
            let pause = index == words.count - 1 || stops
            if index == 0, openingSurahs.contains(surah), ayah == 1 || (surah == 42 && ayah == 2) {
                let names = letters.map { openingNames[$0.base] }
                if names.count <= 5, names.allSatisfy({ $0 != nil }), openings.contains(letters.map(\.base)) {
                    pieces.append(Piece(sounds: [], name: names.compactMap { $0 }.joined(separator: "-"), pause: true))
                    start = true
                    continue
                }
            }
            let sounds = word(letters, start: start, pause: pause)
            // A word starting with a joining alif runs on from the one before.
            if letters[0].base == Letter.wasla, !start, let last = pieces.indices.last,
               pieces[last].name == nil, !pieces[last].pause {
                var before = pieces[last].sounds
                if let k = before.indices.last {
                    switch before[k].vowel {
                    // A long vowel is cut short before the joined word ("fil-ard").
                    case "A": before[k].vowel = "a"
                    case "I": before[k].vowel = "i"
                    case "U": before[k].vowel = "u"
                    // Tanween takes an i to join ("khayranil-...").
                    case "aN", "iN", "uN":
                        before[k].vowel = String(before[k].vowel.prefix(1))
                        before.append(Sound("n", "i"))
                    default: break
                    }
                }
                pieces[last].sounds = before + sounds
                pieces[last].pause = pause
            } else {
                pieces.append(Piece(sounds: sounds, name: nil, pause: pause))
            }
            start = pause
        }
        var parts: [String] = []
        for (index, piece) in pieces.enumerated() {
            let written = piece.name ?? render(piece.sounds)
            guard !written.isEmpty else { continue }
            parts.append(written + (piece.pause && index < pieces.count - 1 ? "," : ""))
        }
        var line = parts.joined(separator: " ")
        while line.hasSuffix(",") { line.removeLast() }
        if let first = line.firstIndex(where: \.isLetter) {
            line.replaceSubrange(first...first, with: line[first].uppercased())
        }
        return line
    }

    // MARK: - Letters and marks

    private struct Letter {
        var base: UInt32
        var marks: Set<UInt32>

        static let hamza: UInt32 = 0x0621, alef: UInt32 = 0x0627, tehMarbuta: UInt32 = 0x0629
        static let lam: UInt32 = 0x0644, meem: UInt32 = 0x0645, reh: UInt32 = 0x0631, heh: UInt32 = 0x0647
        static let waw: UInt32 = 0x0648, feh: UInt32 = 0x0641, alefMaksura: UInt32 = 0x0649, yeh: UInt32 = 0x064A
        static let wasla: UInt32 = 0x0671, tatweel: UInt32 = 0x0640
        static let smallWaw: UInt32 = 0x06E5, smallYeh: UInt32 = 0x06E6
        /// The rub el hizb and sajdah signs.
        static let dropped: Set<UInt32> = [0x06DE, 0x06E9]
    }

    private enum Mark {
        static let fatha: UInt32 = 0x064E, damma: UInt32 = 0x064F, kasra: UInt32 = 0x0650
        static let shadda: UInt32 = 0x0651
        /// The mushaf's sukun (the small head of khah).
        static let sukun: UInt32 = 0x06E1
        static let dagger: UInt32 = 0x0670
        static let maddah: UInt32 = 0x0653, smallMadda: UInt32 = 0x06E4
        static let hamzaAbove: UInt32 = 0x0654, hamzaBelow: UInt32 = 0x0655
        static let smallHighYeh: UInt32 = 0x06E7, smallHighNoon: UInt32 = 0x06E8
        /// A letter written but not said: the round zero (in this text, U+0652) and the upright one.
        static let silent: Set<UInt32> = [0x0652, 0x06DF, 0x06E0]
        /// The small meem of iqlab: on a vowel, it's tanween said as m.
        static let iqlab: Set<UInt32> = [0x06E2, 0x06ED]
        static let tanween: [UInt32: String] = [0x064B: "a", 0x08F0: "a", 0x064C: "u", 0x08F1: "u", 0x064D: "i", 0x08F2: "i"]
        /// Stop signs a reciter usually stops at: qila, lazim, jaiz.
        static let pauses: Set<UInt32> = [0x06D7, 0x06D8, 0x06DA]
        static let otherStops: Set<UInt32> = [0x06D6, 0x06D9, 0x06DB, 0x06DC]
    }

    private static let consonants: [UInt32: String] = [
        0x0628: "b", 0x062A: "t", 0x062B: "th", 0x062C: "j", 0x062D: "h", 0x062E: "kh", 0x062F: "d",
        0x0630: "dh", 0x0631: "r", 0x0632: "z", 0x0633: "s", 0x0634: "sh", 0x0635: "s", 0x0636: "d",
        0x0637: "t", 0x0638: "z", 0x0639: "`", 0x063A: "gh", 0x0641: "f", 0x0642: "q", 0x0643: "k",
        0x0644: "l", 0x0645: "m", 0x0646: "n", 0x0647: "h", 0x0648: "w", 0x064A: "y", 0x0621: "'",
        0x0629: "t", 0x0649: "y",
    ]

    /// The surahs that open with letters read by their names, and those openings.
    private static let openingSurahs: Set<Int> = [2, 3, 7, 10, 11, 12, 13, 14, 15, 19, 20, 26, 27, 28, 29, 30, 31, 32,
                                                   36, 38, 40, 41, 42, 43, 44, 45, 46, 50, 68]
    private static let openings: Set<[UInt32]> = Set(["الم", "المص", "الر", "المر", "كهيعص", "طه", "طسم", "طس", "يس",
                                                      "ص", "حم", "عسق", "ق", "ن"].map { $0.unicodeScalars.map(\.value) })
    private static let openingNames: [UInt32: String] = [
        0x0627: "Alif", 0x0644: "Laam", 0x0645: "Meem", 0x0635: "Saad", 0x0631: "Raa", 0x0643: "Kaaf",
        0x0647: "Haa", 0x064A: "Yaa", 0x0639: "'Ayn", 0x0637: "Taa", 0x0633: "Seen", 0x062D: "Haa",
        0x0642: "Qaaf", 0x0646: "Noon",
    ]

    /// A word's letters, each with the marks written on it.
    private static func letters(_ word: String) -> [Letter] {
        var out: [Letter] = []
        for scalar in word.decomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.properties.generalCategory == .nonspacingMark {
                if !out.isEmpty { out[out.count - 1].marks.insert(scalar.value) }
            } else {
                out.append(Letter(base: scalar.value, marks: []))
            }
        }
        return out
    }

    // MARK: - Sounds

    /// A consonant (possibly doubled, or empty) and the vowel after it: a, i, u, long A, I, U,
    /// or tanween aN, iN, uN.
    private struct Sound {
        var consonant: String
        var vowel: String
        /// Tanween written with its alif: said "aa" at a stop.
        var alif = false
        /// A pronoun's long vowel (the small waw or yeh): dropped at a stop.
        var silah = false
        init(_ consonant: String, _ vowel: String = "") {
            self.consonant = consonant
            self.vowel = vowel
        }
    }

    private struct Piece {
        var sounds: [Sound]
        var name: String?
        var pause: Bool
    }

    private static func word(_ letters: [Letter], start: Bool, pause: Bool) -> [Sound] {
        var sounds: [Sound] = []
        let n = letters.count
        let bases = letters.map(\.base)
        let isAllah = (0..<max(0, n - 2)).contains { bases[$0] == Letter.lam && bases[$0 + 1] == Letter.lam && bases[$0 + 2] == Letter.heh }
        /// The article's lam was taken on by the sun letter after it.
        var sunArticle = false
        func lengthen(from short: String, to long: String) -> Bool {
            guard let k = sounds.indices.last, sounds[k].vowel == short else { return false }
            sounds[k].vowel = long
            return true
        }
        for j in 0..<n {
            var base = letters[j].base
            let marks = letters[j].marks
            if !marks.isDisjoint(with: Mark.silent) { continue }
            var haraka: String? = marks.contains(Mark.fatha) ? "a" : marks.contains(Mark.kasra) ? "i" : marks.contains(Mark.damma) ? "u" : nil
            var tanween = marks.lazy.compactMap { Mark.tanween[$0] }.first
            if tanween == nil, haraka != nil, !marks.isDisjoint(with: Mark.iqlab) {
                tanween = haraka
                haraka = nil
            }
            let shadda = marks.contains(Mark.shadda)
            let sukun = marks.contains(Mark.sukun)
            let hamza = marks.contains(Mark.hamzaAbove) || marks.contains(Mark.hamzaBelow) || base == Letter.hamza
            let dagger = marks.contains(Mark.dagger)
            let bare = haraka == nil && tanween == nil && !shadda && !sukun && !hamza

            if base == Letter.tatweel {
                if marks.contains(Mark.smallHighNoon) { sounds.append(Sound("n")); continue }
                if marks.contains(Mark.smallHighYeh) { _ = lengthen(from: "i", to: "I"); continue }
                if hamza {
                    base = Letter.hamza
                } else {
                    if dagger, let k = sounds.indices.last, sounds[k].vowel == "a" || sounds[k].vowel.isEmpty { sounds[k].vowel = "A" }
                    continue
                }
            }
            if base == Letter.wasla {
                // Said only at the start: "a" for the article, "u" before a damma, else "i".
                if start, j == 0 {
                    let vowel: String
                    if n > 1, letters[1].base == Letter.lam {
                        vowel = "a"
                    } else if n > 2, letters[2].marks.contains(Mark.damma),
                              !(n > 2 && bases[1] == Letter.meem && bases[2] == Letter.reh) {
                        vowel = "u"
                    } else {
                        vowel = "i"
                    }
                    sounds.append(Sound("", vowel))
                }
                continue
            }
            if base == Letter.smallWaw {
                if lengthen(from: "u", to: "U") { sounds[sounds.count - 1].silah = true }
                continue
            }
            if base == Letter.smallYeh {
                if lengthen(from: "i", to: "I") { sounds[sounds.count - 1].silah = true }
                continue
            }
            if hamza, base == Letter.alef || base == Letter.waw || base == Letter.yeh || base == Letter.alefMaksura {
                base = Letter.hamza
            }
            if base == Letter.alef {
                // A long a after a fatha; after tanween, its seat; otherwise not said.
                if dagger || bare || marks.isSubset(of: [Mark.maddah, Mark.smallMadda]) {
                    if let k = sounds.indices.last {
                        if sounds[k].vowel == "a" { sounds[k].vowel = "A" } else if sounds[k].vowel == "aN" { sounds[k].alif = true }
                    } else {
                        sounds.append(Sound("", "A"))
                    }
                }
                continue
            }
            if base == Letter.waw || base == Letter.yeh, bare {
                if dagger {
                    if let k = sounds.indices.last, sounds[k].vowel == "a" || sounds[k].vowel.isEmpty {
                        sounds[k].vowel = "A"
                    } else {
                        sounds.append(Sound("", "A"))
                    }
                    continue
                }
                if base == Letter.waw, lengthen(from: "u", to: "U") { continue }
                if base == Letter.yeh, lengthen(from: "i", to: "I") { continue }
                // The seat of a dagger alif on the letter after (ٱلصَّلَوٰةَ): not said.
                if j + 1 < n {
                    let next = letters[j + 1]
                    if next.base == Letter.alefMaksura || next.base == Letter.waw, next.marks.contains(Mark.dagger),
                       next.marks.isDisjoint(with: [Mark.fatha, Mark.kasra, Mark.damma]) { continue }
                }
            }
            if base == Letter.alefMaksura, haraka == nil, tanween == nil, !shadda {
                if dagger {
                    if let k = sounds.indices.last, sounds[k].vowel == "a" || sounds[k].vowel.isEmpty { sounds[k].vowel = "A" }
                } else if let k = sounds.indices.last {
                    switch sounds[k].vowel {
                    case "a": sounds[k].vowel = "A"
                    case "aN": sounds[k].alif = true
                    case "i": sounds[k].vowel = "I"
                    default: break
                    }
                }
                continue
            }
            guard let consonant = consonants[base] else { continue }
            // A letter without marks before a doubled one is said as that one (ٱلنَّار: an-naar).
            if bare, j + 1 < n, letters[j + 1].marks.contains(Mark.shadda) {
                if base == Letter.lam,
                   (j > 0 && letters[j - 1].base == Letter.wasla)
                    || (j == 1 && bases[0] == Letter.lam)
                    || (j == 2 && (bases[0] == Letter.waw || bases[0] == Letter.feh) && bases[1] == Letter.lam) {
                    sunArticle = letters[j + 1].base != Letter.lam || (!start && bases[0] == Letter.wasla && !isAllah)
                }
                continue
            }
            let article = base == Letter.lam && sukun && j > 0 && letters[j - 1].base == Letter.wasla
            var written = consonant
            if shadda {
                if sunArticle {
                    written = consonant + "-" + consonant
                } else if j == 0 {
                    // Doubled only by the word before running into it ("min rabbihim").
                    written = consonant
                } else if j == 1, bases[0] == Letter.wasla, !start, base == Letter.lam {
                    written = consonant + "-" + consonant
                } else {
                    written = consonant + consonant
                }
                sunArticle = false
            }
            var vowel = haraka ?? ""
            if base == Letter.hamza, haraka == nil, tanween == nil, marks.contains(Mark.maddah) { vowel = "A" }
            if let tanween { vowel = tanween + "N" }
            if dagger, vowel == "a" || vowel.isEmpty { vowel = "A" }
            sounds.append(Sound(written, vowel))
            // The vocative "yaa" is written joined to the name it calls ("yaa qawmi").
            if j == 0, base == Letter.yeh, dagger, n > 2, letters[1].base != Letter.tatweel { sounds.append(Sound(" ")) }
            if article { sounds.append(Sound("-")) }
        }
        // A hamza starting a word, or right after the article, isn't written.
        for k in sounds.indices where sounds[k].consonant == "'" {
            if k == 0 || sounds[k - 1].consonant == "-" || sounds[k - 1].consonant == " " { sounds[k].consonant = "" }
        }
        if pause, let k = sounds.indices.last {
            if sounds[k].consonant == "t", letters.last?.base == Letter.tehMarbuta {
                sounds[k].consonant = "h"
                sounds[k].vowel = ""
            } else if ["a", "i", "u"].contains(sounds[k].vowel) || sounds[k].silah {
                sounds[k].vowel = ""
            } else if sounds[k].vowel == "aN" {
                sounds[k].vowel = sounds[k].alif ? "A" : ""
            } else if sounds[k].vowel == "iN" || sounds[k].vowel == "uN" {
                sounds[k].vowel = ""
            }
        }
        return sounds
    }

    private static func render(_ sounds: [Sound]) -> String {
        sounds.map { sound in
            let vowel: String
            switch sound.vowel {
            case "A": vowel = "aa"
            case "I": vowel = "ee"
            case "U": vowel = "oo"
            case "aN": vowel = "an"
            case "iN": vowel = "in"
            case "uN": vowel = "un"
            default: vowel = sound.vowel
            }
            return sound.consonant.replacingOccurrences(of: "`", with: "'") + vowel
        }.joined()
    }
}
