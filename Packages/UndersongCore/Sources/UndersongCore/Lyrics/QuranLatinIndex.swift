import Foundation

/// The Quran quoted in Latin letters: a talk's English captions write an ayah the way it's
/// said ("wa ma khalaqtul jinna wal insa illa liyabudun"). Spellings vary (dh or z, ee or i,
/// a doubled letter or not, an h left out), so each ayah's reading (`QuranTransliteration`)
/// and the caption are folded alike, then the caption is lined up letter by letter against
/// the ayahs that share the most of its rarer three-letter runs.
public struct QuranLatinIndex: Sendable {
    public struct Entry: Sendable {
        public let surah: Int
        public let ayah: Int
        /// The ayah in Latin letters, as it's recited.
        public let latin: String
        public init(surah: Int, ayah: Int, latin: String) {
            self.surah = surah
            self.ayah = ayah
            self.latin = latin
        }
    }

    public struct Hit: Sendable, Equatable {
        public let surah: Int
        public let ayah: Int
        /// Folded letters of the caption that matched the ayah's.
        public let letters: Int
        /// The share of the caption's lined-up stretch that matched.
        public let identity: Double
        /// The words of the text the quote is in (see `words(_:)`).
        public let words: ClosedRange<Int>
    }

    private struct Place: Sendable {
        let surah: Int
        let ayah: Int
    }

    private let places: [Place]
    private let letters: [[UInt8]]
    /// Each three-letter run, the ayahs it's in (once each).
    private let grams: [Int32: [Int32]]
    /// How rare each run is: log(ayahs / ayahs with it).
    private let weights: [Int32: Float]
    /// Each ayah's runs' weights, summed: a short ayah said whole shares all of it.
    private let totals: [Float]

    /// The alignment's points: a letter alike, a letter not, a letter left out on one side.
    static let same = 2, differ = -2, gap = -2
    /// What a quote needs: this score, this many letters alike (a short phrase, such as
    /// "inna ma'al usri yusra", has 14), and few English words in it.
    static let minimumScore = 24, minimumLetters = 13
    /// Or, for a short ayah said whole ("qul huwallahu ahad", "rabbi zidni ilma" is only part
    /// of one): this many letters alike, covering this share of the ayah.
    static let wholeAyahLetters = 9, wholeAyahShare = 0.9
    /// Candidates lined up letter by letter: those sharing the most rare runs, those sharing
    /// the largest share of theirs (a short ayah), and those sharing the most with each
    /// stretch of `window` runs of the caption.
    static let candidates = 30, wholeCandidates = 10, stretchCandidates = 6, window = 24
    /// Another surah's ayah lined up this well against the best: the quote is a phrase they share.
    static let asGood = 0.9
    /// The caption's last this many folded letters are looked at.
    static let longestCaption = 220

    public init(_ entries: [Entry]) {
        var places: [Place] = []
        var letters: [[UInt8]] = []
        var grams: [Int32: [Int32]] = [:]
        places.reserveCapacity(entries.count)
        letters.reserveCapacity(entries.count)
        for (k, entry) in entries.enumerated() {
            // The ayah whole: an everyday phrase in it ("alhamdu lillahi…") is part of it.
            let folded = Self.fold(entry.latin, everyday: false).letters
            places.append(Place(surah: entry.surah, ayah: entry.ayah))
            letters.append(folded)
            for gram in Set(Self.grams(folded)) { grams[gram, default: []].append(Int32(k)) }
        }
        let count = Float(max(entries.count, 1))
        let weights = grams.mapValues { log(count / Float($0.count)) }
        self.places = places
        self.letters = letters
        self.grams = grams
        self.weights = weights
        totals = letters.map { Set(Self.grams($0)).reduce(0) { $0 + (weights[$1] ?? 0) } }
    }

    /// The ayah quoted in `text`, if any. Not a phrase many ayahs share ("wa ulaika humul…"
    /// ends dozens), which says nothing of which one is quoted: a talk's half-said "…wa ulaika
    /// hum ulul" of 39:18 showed 24:4.
    public func match(_ text: String) -> Hit? {
        let folded = Self.fold(text)
        var caption = folded.letters, tokenOf = folded.tokenOf
        if caption.count > Self.longestCaption {
            caption = Array(caption.suffix(Self.longestCaption))
            tokenOf = Array(tokenOf.suffix(Self.longestCaption))
        }
        guard caption.filter({ $0 != 0 }).count >= Self.wholeAyahLetters else { return nil }
        // Each three-letter run of the caption, where it is (nil across a phrase left out).
        let runs: [Int32?] = caption.count < 3 ? [] : (0..<(caption.count - 2)).map { i in
            let a = caption[i], b = caption[i + 1], c = caption[i + 2]
            return a == 0 || b == 0 || c == 0 ? nil : Int32(a) << 16 | Int32(b) << 8 | Int32(c)
        }
        // The ayahs sharing the most rare runs with the whole caption, and with each stretch
        // of it: the English around a quote shares runs with long ayahs, and put 39:18 77th.
        var shared = [Float](repeating: 0, count: places.count)
        func score(_ set: Set<Int32>) -> [Int] {
            for k in shared.indices { shared[k] = 0 }
            var touched: [Int] = []
            for gram in set {
                guard let list = grams[gram], let weight = weights[gram] else { continue }
                for k in list {
                    if shared[Int(k)] == 0 { touched.append(Int(k)) }
                    shared[Int(k)] += weight
                }
            }
            return touched
        }
        func top(_ touched: [Int], _ count: Int) -> [Int] {
            var best: [Int] = []
            for k in touched {
                guard best.count < count || shared[k] > shared[best[best.count - 1]] else { continue }
                let at = best.firstIndex { shared[k] > shared[$0] } ?? best.count
                best.insert(k, at: at)
                if best.count > count { best.removeLast() }
            }
            return best
        }
        let touched = score(Set(runs.compactMap { $0 }))
        var leading = top(touched, Self.candidates)
        let whole = touched.filter { totals[$0] > 0 && shared[$0] >= totals[$0] * 0.8 }
            .sorted { shared[$0] > shared[$1] }.prefix(Self.wholeCandidates)
        leading += whole.filter { !leading.contains($0) }
        if runs.count > Self.window {
            for from in stride(from: 0, to: runs.count - Self.window / 2, by: Self.window / 3) {
                let stretch = Set(runs[from..<min(runs.count, from + Self.window)].compactMap { $0 })
                leading += top(score(stretch), Self.stretchCandidates).filter { !leading.contains($0) }
            }
        }
        var aligned: [(k: Int, hit: Hit, score: Int, span: Range<Int>)] = []
        for k in leading {
            let place = places[k]
            let ayah = letters[k]
            let a = Self.align(caption, ayah)
            let identity = Double(a.matches) / Double(max(a.span.count, 1))
            let whole = a.matches >= Self.wholeAyahLetters && identity >= 0.85
                && Double(a.ayahSpan.count) >= Double(ayah.count) * Self.wholeAyahShare
            guard a.score >= Self.minimumScore && a.matches >= Self.minimumLetters || whole else { continue }
            let quoted = a.span.map { tokenOf[$0] }
            aligned.append((k, Hit(surah: place.surah, ayah: place.ayah, letters: a.matches, identity: identity,
                                   words: (quoted.min() ?? 0)...(quoted.max() ?? 0)), a.score, a.span))
        }
        guard let best = aligned.min(by: { $0.score != $1.score ? $0.score > $1.score : ($0.hit.surah, $0.hit.ayah) < ($1.hit.surah, $1.hit.ayah) })
        else { return nil }
        // As good a match in another surah: a phrase many ayahs share. (One surah's own
        // refrain, "fa bi ayyi ala'i rabbikuma tukazziban" or "inna ma'al usri yusra", is
        // its first.)
        guard !aligned.contains(where: { $0.hit.surah != best.hit.surah && Double($0.score) >= Double(best.score) * Self.asGood })
        else { return nil }
        // An English sentence that happens to line up: its words are English ones.
        let tokens = Self.words(text).map { $0.lowercased() }
        let quoted = Set(best.span.map { tokenOf[$0] }).filter { $0 >= 0 && $0 < tokens.count }
        let english = quoted.filter { ScreenTextInterpreter.englishWords.contains(tokens[$0]) }.count
        guard english <= 1, Double(english) <= Double(quoted.count) * 0.25 else { return nil }
        return best.hit
    }

    /// The words of `text`, as `Hit.words` counts them.
    public static func words(_ text: String) -> [Substring] {
        text.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" })
    }

    /// `text` with the words in `range` (as `words(_:)` counts them) replaced by `replacement`,
    /// with the quote marks around them (`says: " ulaika … ulul` → `says: (Quran 39:18)`).
    public static func replacing(_ range: ClosedRange<Int>, in text: String, with replacement: String) -> String {
        let all = words(text)
        guard all.indices.contains(range.lowerBound) else { return text }
        var lower = all[range.lowerBound].startIndex
        var upper = all[min(range.upperBound, all.count - 1)].endIndex
        if let mark = text[..<lower].lastIndex(where: { !$0.isWhitespace }), quoteMarks.contains(text[mark]) { lower = mark }
        if upper < text.endIndex, quoteMarks.contains(text[upper]) { upper = text.index(after: upper) }
        var out = text
        out.replaceSubrange(lower..<upper, with: replacement)
        return out
    }

    private static let quoteMarks: Set<Character> = ["\"", "“", "”", "„", "«", "»"]

    // MARK: Folding

    /// Phrases said in any talk on the deen, which the Quran happens to contain too
    /// ("rahmatullahi wa barakatuh" is in 11:73): saying them isn't quoting it.
    static let everydayPhrases: [[UInt8]] = [
        "assalamu alaikum wa rahmatullahi wa barakatuh", "assalamu alaikum wa rahmatullah", "assalamu alaikum",
        "wa alaikum assalam wa rahmatullahi wa barakatuh", "wa rahmatullahi wa barakatuh",
        "wa alaikum assalam", "salamun alaikum", "subhanahu wa taala", "subhanallah", "alhamdulillah",
        "allahu akbar", "allah ho akbar", "bismillah hir rahman nir raheem", "bismillahir rahmanir rahim", "bismillah",
        "insha allah", "inshallah", "masha allah", "mashallah", "jazakallahu khairan", "jazakallah khair", "jazakallah",
        "astaghfirullah", "la ilaha illallah", "la ilaha illa allah", "muhammadur rasulullah", "muhammad rasulullah",
        "sallallahu alaihi wasallam", "sallallahu alayhi wa sallam", "alaihis salam", "alayhis salaam",
        "radiallahu anhu", "radiallahu anha", "radiallahu anhum", "rahimahullah", "allah taala", "azza wa jall",
        "inna lillahi wa inna ilayhi rajiun", "la hawla wa la quwwata illa billah", "barakallahu feek",
    ].map { foldLetters($0) }.sorted { $0.count > $1.count }

    /// Folded letters (a stretch of an everyday phrase as a 0, which lines up with nothing,
    /// unless `everyday` is false), and for each, the word of `text` it came from.
    static func fold(_ text: String, everyday: Bool = true) -> (letters: [UInt8], tokenOf: [Int]) {
        var letters: [UInt8] = [], tokenOf: [Int] = []
        for (t, word) in words(text).enumerated() {
            for letter in foldLetters(String(word)) where letters.last != letter {
                letters.append(letter)
                tokenOf.append(t)
            }
        }
        // Everyday phrases out, longest first.
        for phrase in everydayPhrases where everyday && phrase.count <= letters.count {
            var i = 0
            while i + phrase.count <= letters.count {
                if letters[i] == phrase[0], Array(letters[i..<(i + phrase.count)]) == phrase {
                    letters.replaceSubrange(i..<(i + phrase.count), with: [0])
                    tokenOf.replaceSubrange(i..<(i + phrase.count), with: [tokenOf[i]])
                }
                i += 1
            }
        }
        return (letters, tokenOf)
    }

    /// Lower case a to z only, with the spellings a reading can have made alike: dh, th, sh,
    /// kh, gh as z, s, s, k, g; q as k; e and o as i and u; y and w as i and u; no h; and a
    /// letter repeated as one.
    static func foldLetters(_ text: String) -> [UInt8] {
        let plain = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        let raw = plain.utf8.filter { $0 >= 97 && $0 <= 122 }
        var out: [UInt8] = []
        out.reserveCapacity(raw.count)
        var i = 0
        func add(_ c: Character) {
            let b = c.asciiValue!
            if out.last != b { out.append(b) }
        }
        while i < raw.count {
            let c = raw[i]
            if i + 1 < raw.count, raw[i + 1] == 104 /* h */ {
                switch c {
                case 100: add("z"); i += 2; continue     // dh
                case 116, 115: add("s"); i += 2; continue // th, sh
                case 107: add("k"); i += 2; continue     // kh
                case 103: add("g"); i += 2; continue     // gh
                case 112: add("f"); i += 2; continue     // ph
                default: break
                }
            }
            switch c {
            case 104: break                               // h
            case 113, 99, 120: add("k")                   // q, c, x
            case 101, 121: add("i")                       // e, y
            case 111, 119, 118: add("u")                  // o, w, v
            default: if out.last != c { out.append(c) }
            }
            i += 1
        }
        return out
    }

    static func grams(_ letters: [UInt8]) -> [Int32] {
        guard letters.count >= 3 else { return [] }
        var out: [Int32] = []
        out.reserveCapacity(letters.count - 2)
        for i in 0..<(letters.count - 2) {
            let a = letters[i], b = letters[i + 1], c = letters[i + 2]
            guard a != 0, b != 0, c != 0 else { continue }
            out.append(Int32(a) << 16 | Int32(b) << 8 | Int32(c))
        }
        return out
    }

    // MARK: Lining up

    /// The best local alignment of `caption` within `ayah` (Smith–Waterman): its score, the
    /// letters alike in it, and the stretches of the caption and of the ayah it covers.
    static func align(_ caption: [UInt8], _ ayah: [UInt8]) -> (score: Int, matches: Int, span: Range<Int>, ayahSpan: Range<Int>) {
        let m = caption.count, n = ayah.count
        guard m > 0, n > 0 else { return (0, 0, 0..<0, 0..<0) }
        let width = n + 1
        var h = [Int32](repeating: 0, count: (m + 1) * width)
        var best: Int32 = 0, bi = 0, bj = 0
        for i in 1...m {
            let c = caption[i - 1]
            for j in 1...n {
                let alike = c != 0 && c == ayah[j - 1]
                let diagonal = h[(i - 1) * width + j - 1] + Int32(alike ? same : differ)
                let up = h[(i - 1) * width + j] + Int32(gap)
                let left = h[i * width + j - 1] + Int32(gap)
                let v = max(0, diagonal, up, left)
                h[i * width + j] = v
                if v > best { best = v; bi = i; bj = j }
            }
        }
        // Back through the alignment: the letters alike, and where in the caption it starts.
        var i = bi, j = bj, matches = 0
        while i > 0, j > 0, h[i * width + j] > 0 {
            let v = h[i * width + j]
            let alike = caption[i - 1] != 0 && caption[i - 1] == ayah[j - 1]
            if v == h[(i - 1) * width + j - 1] + Int32(alike ? same : differ) {
                if alike { matches += 1 }
                i -= 1
                j -= 1
            } else if v == h[(i - 1) * width + j] + Int32(gap) {
                i -= 1
            } else {
                j -= 1
            }
        }
        return (Int(best), matches, i..<bi, j..<bj)
    }
}
