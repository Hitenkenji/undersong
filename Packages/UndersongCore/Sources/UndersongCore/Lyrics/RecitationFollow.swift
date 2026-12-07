import Foundation

/// A recitation being followed: the surah, the ayah and word last heard, and the reciter's
/// pace, so the card can show where the reciter has got to by now rather than where they
/// were when the words were heard (the words reach the app several seconds late).
public struct RecitationFollow: Sendable, Equatable {
    public var surah: Int
    /// The ayah (1-based) and word in it (0-based) last heard, and when they were recited.
    public private(set) var ayah: Int
    public private(set) var word: Int
    public private(set) var heardAt: TimeInterval
    /// Words in each ayah of the text the heard words are matched against.
    public let wordCounts: [Int]
    /// Seconds per word, pauses between ayahs included: a guess on the slow side until it's
    /// learnt from one heard place to the next.
    public private(set) var secondsPerWord: Double = 1.4
    public private(set) var paceSamples = 0
    /// Something else is heard after each ayah (a translation read out, a talk on it): the
    /// card waits at the end of the ayah heard until the next one is, and the pace is learnt
    /// within ayahs only.
    public var waitsBetweenAyahs = false
    /// Where and when the recitation was first heard.
    public let startAyah: Int, startWord: Int, startedAt: TimeInterval
    /// Letters in each word of each ayah: a word takes about as long as its letters (one
    /// drawn out at an ayah's end several short ones' time). All 1 when not given.
    public let letters: [[Int]]
    /// Seconds of the reciter's voice per letter, pauses left out, once learnt from places
    /// heard 8 letters or more apart (see `heard`).
    public private(set) var secondsPerLetter: Double?
    /// A reciter's usual seconds of voice per letter, before theirs is learnt: about
    /// Alafasy's murattal (al-Mulk's 2nd ayah, 53 letters, took 13.8 s with its pause).
    public static let usualSecondsPerLetter = 0.2
    /// A pause in the reciter's voice that the voice came back after: where it began, in
    /// seconds of voice from the place last heard (less than 0 before it), and how long.
    public struct VoicePause: Sendable, Equatable {
        public var at: TimeInterval
        public var length: TimeInterval
        public init(at: TimeInterval, length: TimeInterval) {
            self.at = at
            self.length = length
        }
    }
    /// A reciter's usual pause at an ayah's end, before theirs is known. They differ about
    /// fivefold: Sudais's are about 0.4 s, Alafasy's 0.4 to 0.8, Minshawi's 1.2, Husary's 2.3.
    public static let usualEndPause: TimeInterval = 0.8
    /// With only the first place heard, the pause that ends its ayah (see `predicted`):
    /// held until a second place was heard instead, the card waited 3 s past Minshawi's and
    /// 16 s past Husary's next ayah (its first words misheard), and 2 s past Sudais's. Their
    /// pauses there, as the app hears them: 0.6 to 1.8 s.
    public static let firstPlaceEndPause: TimeInterval = 0.6
    /// This reciter's pauses at ayahs' ends, as heard: the longest pause between the last
    /// place heard in an ayah and the first in the next (see `noteEndPause`). The last few.
    public private(set) var endPauses: [TimeInterval] = []
    /// This reciter's pause at an ayah's end: the middle of those heard, with the usual one
    /// counted in until there are two.
    public var endPause: TimeInterval {
        let sorted = (endPauses.count >= 2 ? endPauses : endPauses + [Self.usualEndPause]).sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    public mutating func noteEndPause(_ length: TimeInterval) {
        guard length > 0 else { return }
        endPauses = Array((endPauses + [length]).suffix(5))
    }

    /// The same reciter going on from `other` (the next surah, or the right one found after a
    /// wrong one): their pace and end pause as learnt, not the usual ones again. Taken from
    /// At-Taghabun to al-Mulk at the usual 0.2 s a letter, Husary's (about twice that) put
    /// his 3 s breath at al-Mulk 3's mark near the ayah's end, and the card went on 9.8 s early.
    public mutating func carryReciter(from other: RecitationFollow) {
        if secondsPerLetter == nil, let pace = other.secondsPerLetter {
            secondsPerLetter = pace
            heardSecondsPerLetter = other.heardSecondsPerLetter
        }
        if paceSamples == 0, other.paceSamples > 0 {
            secondsPerWord = other.secondsPerWord
            paceSamples = 1
        }
        if endPauses.isEmpty { endPauses = other.endPauses }
    }

    /// The words in each ayah (0-based, index 0 is ayah 1) after which the mushaf marks a
    /// place to pause (ۖ ۗ ۚ ۘ ۛ ۜ): a reciter's breath there isn't the ayah's end.
    public var stops: [[Int]] = []

    /// Places heard, in letters into the surah, with the seconds of voice heard by then.
    private var voicedPlaces: [VoicedPlace] = []
    struct VoicedPlace: Sendable, Equatable {
        var letter: Int
        var voiced: TimeInterval
    }

    public init(surah: Int, ayah: Int, word: Int, heardAt: TimeInterval, wordCounts: [Int], letters: [[Int]]? = nil) {
        self.surah = surah
        self.ayah = ayah
        self.word = word
        self.heardAt = heardAt
        let counts = wordCounts.isEmpty ? [1] : wordCounts.map { max(1, $0) }
        self.wordCounts = counts
        // Only when they fit the words counted: one count per word of each ayah.
        if let letters, letters.count == counts.count, zip(letters, counts).allSatisfy({ $0.count == $1 }) {
            self.letters = letters.map { $0.map { max(1, $0) } }
        } else {
            self.letters = counts.map { Array(repeating: 1, count: $0) }
        }
        startAyah = ayah
        startWord = word
        startedAt = heardAt
    }

    /// A word's place in the whole surah, in letters: where it begins.
    public func letterPlace(ayah: Int, word: Int) -> Int {
        let a = max(1, min(ayah, letters.count + 1))
        let before = letters.prefix(a - 1).reduce(0) { $0 + $1.reduce(0, +) }
        guard a <= letters.count else { return before }
        return before + letters[a - 1].prefix(max(0, word)).reduce(0, +)
    }

    /// Seconds of voice a letter takes: as learnt, or a reciter's usual; a word's when
    /// letters aren't known.
    public var letterPace: Double {
        if let secondsPerLetter { return secondsPerLetter }
        return letters.allSatisfy { $0.allSatisfy { $0 == 1 } } ? secondsPerWord : Self.usualSecondsPerLetter
    }

    /// Where the reciter has likely got to, from the last place heard, by the seconds of
    /// their voice heard since (`voiced`): the pauses between ayahs, and the sound stopping,
    /// don't move it on. Into the next ayah only once the voice paused near where this one
    /// should end and came back: the first pause from 85% of the way on; from halfway on,
    /// only one clearly longer than a breath and nearly as long as this reciter's pause at an
    /// ayah's end (`endPause`: the pace is known roughly, and a reciter can finish early);
    /// any pause after the place heard, or just before it (its word's time is known to a
    /// second or so), when that place is the ayah's last word or so. Or a good while after
    /// it should have ended with the voice still going (a reciter who runs ayahs together;
    /// not `voiceOn` false, the sound ended or paused). No further than the end of the next
    /// ayah, unless it and the ones after it ended at pauses too (`ayahsOn`), nor than 12 s
    /// of voice on; at the end of this ayah while something else comes
    /// between ayahs, or `holding`. With only the first place heard (`firstPlace`: a
    /// translation may be read after each ayah, and its words come in clips), only after a
    /// clear pause (`firstPlaceEndPause`), not a breath, and not by running on.
    /// `breath`: a pause just after the place heard, before the ayah's last words (the clip
    /// the place was heard in was cut at it, the place its last word): not its end. The next
    /// word began after it, and the card goes on from that word's start then (from the place
    /// heard, with the breath left out, when it came well after the place's word should have
    /// ended): Sudais's breath before al-Mulk 9's "كبير", heard at "ضلال", was taken for its
    /// end, and running on as from "ضلال", the card was still 1.7 s early.
    /// Not one as long as `veryLongPause`, which no breath is: the clip was cut at the ayah's
    /// end with its last words not heard (Alafasy's 6.2 s pause after al-Mulk 1, heard as far
    /// as "الملك", was taken for a breath, and the card waited 4.5 s into the 2nd).
    public func predicted(voiced: TimeInterval, pauses: [VoicePause], holding: Bool = false, voiceOn: Bool = true,
                          firstPlace: Bool = false, breath: VoicePause? = nil) -> (ayah: Int, word: Int) {
        if let breath, breath.length < veryLongPause, word < (letters[safe: ayah - 1]?.count ?? 1) - 1 {
            let rest = pauses.filter { $0 != breath }
            // The word after the place began when the voice came back: from there, as long as
            // the breath came about when the place's word would have ended (its time is known
            // to a second or so). Sudais's breath after al-Mulk 9's "شيء", 0.8 s on, left out
            // and the rest run on from "شيء" as heard, put his breath before "كبير" at 95% of
            // the way, and the card went on 3.2 s early.
            guard breath.at >= 0, word == (letters[safe: ayah - 1]?.count ?? 1) - 2 || breath.at <= Self.wordTimeKnownTo else {
                // Only that pause left out, while it could be a breath before the last words
                // (Sudais's before al-Mulk 9's "كبير", 2.5 s of voice after "أنتم", its clip's
                // words not back yet). Not well past where the pace puts the end: a later
                // clip's, its words lost (Alafasy's after al-Mulk 6, 4.5 s after "جهنم", heard
                // as "موسیقی": the card went on by pace, 2.8 s late).
                let here = letterPlace(ayah: ayah, word: word) + (letters[safe: ayah - 1]?[safe: word] ?? 1) / 2
                let expected = Double(max(0, letterPlace(ayah: ayah + 1, word: 0) - here)) * max(0.02, letterPace)
                let past = breath.at >= expected * Self.wellPastTheEnd
                return predicted(voiced: voiced, pauses: past ? pauses : rest, holding: holding, voiceOn: voiceOn, firstPlace: firstPlace)
            }
            var next = self
            next.word = word + 1
            return next.predicted(voiced: voiced - breath.at, pauses: rest.map { VoicePause(at: $0.at - breath.at, length: $0.length) },
                                  holding: holding, voiceOn: voiceOn, firstPlace: firstPlace, fromWordStart: true)
        }
        return predicted(voiced: voiced, pauses: pauses, holding: holding, voiceOn: voiceOn, firstPlace: firstPlace, fromWordStart: false)
    }

    /// A word's time is known to about this many seconds of voice.
    static let wordTimeKnownTo: TimeInterval = 1.0

    /// Two pauses with only a moment of sound between them (a click, a breath drawn in): one
    /// pause, as long as both and that moment. Minshawi's after al-Mulk 1, heard as 1 s and
    /// 1.8 s a tenth of a second of voice apart, was taken for a breath before its last
    /// word, and the card went on 2.5 s late. Only where the ayah may end (`from` seconds of
    /// voice on): his stop at al-Mulk 9's "من شيء", joined so, ended it 12 words early.
    public static func joined(_ pauses: [VoicePause], from: TimeInterval = -.infinity) -> [VoicePause] {
        var out: [VoicePause] = []
        for p in pauses.sorted(by: { $0.at < $1.at }) {
            if let last = out.last, last.at >= from, p.at - last.at < Self.blip {
                out[out.count - 1] = VoicePause(at: last.at, length: last.length + max(0, p.at - last.at) + p.length)
            } else {
                out.append(p)
            }
        }
        return out
    }

    /// Less voice than this between two pauses is a moment of sound in one (see `joined`).
    static let blip: TimeInterval = 0.25

    /// `fromWordStart`: the place's word began then (rather than was being said).
    private func predicted(voiced: TimeInterval, pauses: [VoicePause], holding: Bool, voiceOn: Bool,
                           firstPlace: Bool, fromWordStart: Bool) -> (ayah: Int, word: Int) {
        let pace = max(0.02, letterPace)
        let lead = min(max(0, voiced), 12)
        // The word heard was being said then: from its middle (from its start, when it began then).
        let here = letterPlace(ayah: ayah, word: word) + (fromWordStart ? 0 : (letters[safe: ayah - 1]?[safe: word] ?? 1) / 2)
        let thisEnd = letterPlace(ayah: ayah + 1, word: 0)
        let expected = Double(max(0, thisEnd - here)) * pace
        let stays = waitsBetweenAyahs || holding || ayah >= letters.count
        let atLastWord = word >= (letters[safe: ayah - 1]?.count ?? 1) - 1
        var target: Int
        var reached = ayah + 1
        if stays {
            target = min(here + Int(lead / pace), thisEnd - 1)
        } else if let found = endOfAyah(in: firstPlace ? pauses.filter { $0.length >= Self.firstPlaceEndPause } : pauses,
                                         expected: expected, lead: max(0, voiced), marks: marks(in: ayah, from: here, pace: pace),
                                         atLastWord: atLastWord, slower: slower,
                                         lastWord: Double(letters[safe: ayah - 1]?.last ?? 1) * pace,
                                         wordLeft: word >= (letters[safe: ayah - 1]?.count ?? 1) - 2) {
            // The next ayah began when the voice came back after that pause. (A pause more than
            // 12 s of voice on counts too: Ayat al-Kursi's end came 12.1 s after the place
            // last heard in it, and the card waited past it, 3 s into the next ayah.)
            // Or after a longer one soon after it, before the next ayah could have got far: the
            // one found was a dip in the last word drawn out (Sudais's "السعير" at al-Mulk 5's
            // end, 0.4 s, then his 0.6 s end 1.3 s of voice on: counted from the dip, the card
            // ran through the 6th and showed the 7th 3 s early).
            var pause = found
            let lastWord = Double(letters[safe: ayah - 1]?.last ?? 1) * pace
            let nextLength = Double(letterPlace(ayah: ayah + 2, word: 0) - letterPlace(ayah: ayah + 1, word: 0)) * pace
            let soon = min(Self.lastWordWindow.upperBound, max(Self.lastWordWindow.lowerBound, lastWord * 2.5), nextLength * 0.4)
            if let longer = pauses.filter({ $0.at > found.at && $0.at <= found.at + soon && $0.at <= lead && $0.length > found.length })
                .max(by: { $0.length < $1.length }) {
                pause = longer
            }
            // And on through the ayahs after it that ended at a pause too (not from the first
            // place alone: a translation may come after it, nor from a place heard over 12 s of
            // voice ago: Husary's breath at al-Mulk 5's mark, 21 s of voice after the place
            // heard in the 4th, nothing heard since, ran the card on into the 6th).
            let on = firstPlace || voiced > Self.chainsWithin ? (ayah: ayah + 1, since: pause.at)
                : ayahsOn(from: ayah + 1, since: pause.at, voiced: max(0, voiced), pauses: pauses, pace: pace)
            reached = on.ayah
            target = letterPlace(ayah: on.ayah, word: 0) + Int(min(max(0, voiced) - on.since, 12) / pace)
        } else if voiceOn, !firstPlace, lead >= expected * slower * 1.5 + Self.lastWordDrawnOut {
            // Not sooner: a reciter's last words are drawn out longer than their pace says
            // (Husary's 3rd ayah of al-Mulk ran on at 125% + 0.5 s, 2.7 s before it ended).
            // Heard at the last word itself, longer still: Alafasy's "المصير", placed 2 s after
            // he began it (Scribe answering within a second), ran the card into al-Mulk 7 5 s
            // early, before the word and his pause after it were done. At the word before it
            // as well: Sudais's "كبير" after al-Mulk 9's "ضلال" (heard 2.8 s of voice before)
            // still had 2 s to go when the card ran on into the 10th. At a slow reciter's pace
            // as heard (`slower`): Husary's "هل ترى من فطور", 10 letters at the 0.277 s learnt,
            // ran on after 5.2 s of voice, 2.4 s before al-Mulk 4 began. Mid-ayah too, the last
            // word drawn out still to come: Husary's al-Mulk 1 from "على", four words left, ran
            // on 1.5 times the pace + 1 s on, 2.5 s before it ended.
            target = here + Int(lead / pace)
        } else {
            target = min(here + Int(lead / pace), thisEnd - 1)
        }
        let nextEnd = letterPlace(ayah: min(reached + 1, letters.count + 1), word: 0) - 1
        target = max(0, min(target, nextEnd))
        // Back from letters to the ayah and word.
        var a = 1
        while a < letters.count, target >= letters[a - 1].reduce(0, +) {
            target -= letters[a - 1].reduce(0, +)
            a += 1
        }
        var w = 0
        let words = letters[a - 1]
        while w < words.count - 1, target >= words[w] {
            target -= words[w]
            w += 1
        }
        return (a, w)
    }

    /// The pause the ayah being recited ended at, if one has come (see `predicted(voiced:)`).
    /// Breaths inside an ayah are as long as the pauses at its ends for most reciters (as the
    /// app hears them, 0.4 to 1 s inside Ayat al-Kursi, 0.8 to 4.8 s at al-Mulk's ends):
    /// where the pause comes says more than how long it is. Crossing at any pause as long as
    /// the reciter's end pause from halfway on put the card 3.5 to 14.5 s early on Ayat
    /// al-Kursi; from 85% on, it was within 0.6 s.
    /// A pause twice the reciter's end pause and more counts from 30% on: no breath is that
    /// long, and the place last heard can be well behind (Alafasy's 4.8 s pause after al-Mulk's
    /// 4th ayah came 1.7 s of voice after a place the pace put 4.3 s from its end, and the card
    /// waited 5.8 s into the 5th). Not one over 8 s: that's the sound stopped, not a pause.
    /// From 85% on, not a breath much shorter than this reciter's end pause: Alafasy's 0.4 s
    /// breaths, where the pace put Ayat al-Kursi's and al-Mulk's 5th's ends (his last words
    /// drawn out), crossed them 7 and 2.5 s early; his ends there were 0.8 to 1 s. From
    /// halfway on, not a pause nearer a place the mushaf marks to pause at than to the end
    /// (`marks`, in seconds of voice from the place heard): his 1.8 s breath after al-Mulk 3's
    /// "تفاوت" crossed it 6.4 s early.
    /// A pause where the mushaf marks one uses that mark up: the next is nearer another mark,
    /// or the end. Nearer a mark at this reciter's pace, or at their pace as heard when it's
    /// slower (`slower`): Husary's 1.6 s breath at al-Mulk 2's "عملا ۚ", 6.8 s of voice after
    /// "ليبلوكم", was nearer its end at the 0.274 s a letter learnt, nearer the mark at the
    /// 0.33 heard, and the card went on 6.9 s early.
    /// `lastWord`: the seconds of voice the ayah's last word takes at the reciter's pace.
    private func endOfAyah(in pauses: [VoicePause], expected: TimeInterval, lead: TimeInterval, fromItsStart: Bool = false,
                           marks: [TimeInterval] = [], atLastWord: Bool = true, slower: Double = 1, lastWord: TimeInterval = 0,
                           wordLeft: Bool = false) -> VoicePause? {
        // A word or so left: by the pace, or by the words (a slow reciter's long last words:
        // Husary heard at al-Mulk 2's "العزيز", "الغفور" left, 2.5 s at his pace, and his 2.4 s
        // pause after it, too soon for halfway, left the card waiting for the next reply, 1.9 s).
        let near = (expected < 1.5 || wordLeft) && !fromItsStart
        let heard = Self.joined(pauses.filter { $0.at <= lead }, from: near ? -.infinity : expected * 0.85)
        let long = max(1.5, endPause * Self.nearlyAnEndPause), veryLong = veryLongPause
        let breath = max(0.35, endPause * Self.chainedEndPause)
        if near {
            // At its last word, a pause from a little before it (its time is known to a second
            // or so), not a dip in the word itself (`lastWordDip`). Short of it, only a breath
            // or longer once it's been heard: Sudais's 0.39 s one before al-Mulk 9's "ضلال كبير",
            // heard at "ضلال", was taken for its end, and his real one, 2.6 s long, for the 10th's.
            // Well past its last word, drawn out as it is, a shorter one too: Alafasy's 0.8 s
            // between al-Mulk 3 and 4, 3.3 s of voice after "من" (his end pause learnt as
            // 2.4 s), was let go, and the card ran on 1.7 s into the 4th.
            // Short of the last word, a pause shorter than a clear end (`long`) is as likely the
            // breath before it: clips are cut at pauses, and the place heard is the word before
            // such a breath. Sudais's before al-Mulk 9's "كبير", 0.4 to 0.6 s, as long as his ends,
            // put the card on the 10th 2 to 3 s early in three runs of five. The end once the
            // voice has gone on past the last word drawn out (`lastWordWindow`) with no other
            // pause; a pause after it could have begun, within that, is the end instead.
            let dip = max(0.35, min(Self.longestBreath, endPause * Self.lastWordDip))
            if atLastWord { return heard.first { $0.at >= -1.2 && $0.length >= dip } }
            if let p = heard.first(where: { $0.at >= 0 && $0.length >= breath }) {
                if p.length >= long { return p }
                let window = min(Self.lastWordWindow.upperBound, max(Self.lastWordWindow.lowerBound, lastWord * 2.5))
                if let end = heard.first(where: { $0.at >= p.at + lastWord * 0.5 && $0.at <= p.at + window && $0.length >= breath }) { return end }
                return lead - p.at >= window ? p : nil
            }
            let wellPast = max(0.35, min(Self.longestBreath, breath))
            return heard.first { $0.at >= expected * Self.wellPastTheEnd + Self.lastWordDrawnOutBy && $0.length >= wellPast }
        }
        // Well past where the pace puts the end, a shorter one ends it too.
        let pastTheEnd = max(0.35, min(Self.longestBreath, breath))
        var ahead = marks.filter { $0 < expected }
        // The mark ahead it's nearest, if it's nearer one than the end.
        func mark(at p: VoicePause) -> Int? {
            for scale in slower > 1 ? [1.0, slower] : [1.0] {
                let end = expected * scale
                if let i = ahead.indices.filter({ abs(p.at - ahead[$0] * scale) < abs(p.at - end) })
                    .min(by: { abs(p.at - ahead[$0] * scale) < abs(p.at - ahead[$1] * scale) }) { return i }
            }
            return nil
        }
        for p in heard {
            let marked = mark(at: p)
            if (p.at >= expected * 0.85 && p.length >= breath)
                || (p.at >= expected * Self.wellPastTheEnd && p.length >= pastTheEnd)
                // Not for the ayahs run through after the next: their whole length is known,
                // and a long breath partway through one (Sudais's 2.6 s at al-Mulk 9's end,
                // taken for the 10th's, which had just begun) put the card on the 11th 8 s early.
                || (!fromItsStart && p.at >= expected * 0.5 && p.length >= long && marked == nil)
                || (!fromItsStart && p.at >= expected * 0.3 && p.length >= veryLong && p.length <= Self.longestEndPause && marked == nil) {
                return p
            }
            if let marked, p.at > 0, p.length >= breath { ahead.removeFirst(marked + 1) }
        }
        return nil
    }

    /// The places this ayah's mushaf marks to pause at that are still ahead of `from` (in
    /// letters into the surah), in seconds of voice at `pace`.
    private func marks(in ayah: Int, from: Int, pace: Double) -> [TimeInterval] {
        guard let words = letters[safe: ayah - 1], let marked = stops[safe: ayah - 1] else { return [] }
        return marked.filter { $0 < words.count - 1 }.compactMap { word in
            let ahead = letterPlace(ayah: ayah, word: word + 1) - from
            return ahead > 0 ? Double(ahead) * pace : nil
        }
    }

    /// From the start of `ayah` (the next one), begun `since` seconds of voice after the place
    /// heard: on through the ayahs after it that ended at a pause as well, from 85% of the
    /// way on (see `endOfAyah`), and not a short breath (`chainedEndPause`). Ad-Duha's ayahs
    /// take 2 to 4 s each, and a place is heard every 5 s or so, a second or two late: no
    /// further than the next ayah, the card was 3.4 and 5.7 s late on two of them, and 8 s
    /// on al-Mulk's 19th. Up to three ayahs on from the place heard.
    private func ayahsOn(from start: Int, since: TimeInterval, voiced: TimeInterval, pauses: [VoicePause], pace: Double) -> (ayah: Int, since: TimeInterval) {
        var on = (ayah: start, since: since)
        let shortest = max(0.35, endPause * Self.chainedEndPause)
        while on.ayah < min(ayah + 3, letters.count) {
            let expected = Double(letterPlace(ayah: on.ayah + 1, word: 0) - letterPlace(ayah: on.ayah, word: 0)) * pace
            let after = pauses.filter { $0.at > on.since && $0.length >= shortest }
                .map { VoicePause(at: $0.at - on.since, length: $0.length) }
            guard let end = endOfAyah(in: after, expected: expected, lead: voiced - on.since, fromItsStart: true,
                                      marks: marks(in: on.ayah, from: letterPlace(ayah: on.ayah, word: 0), pace: pace)) else { break }
            on = (on.ayah + 1, on.since + end.at)
        }
        return on
    }

    /// Past the next ayah only within this many seconds of voice of the place heard.
    static let chainsWithin: TimeInterval = 12

    /// No breath is this long: twice the reciter's end pause, 2.5 s at least (see `endOfAyah`).
    public var veryLongPause: TimeInterval { max(2.5, endPause * 2) }

    /// Past the next ayah, a pause ends an ayah only if it's at least this share of the
    /// reciter's end pause.
    static let chainedEndPause = 0.6
    /// From halfway on, a pause this share of the reciter's end pause and more (and 1.5 s at
    /// least) ends the ayah: their pauses there vary. Minshawi's 1.81 s at al-Mulk 5's end,
    /// 76% of the way, his learnt 2 s, was taken for a breath and the card waited 5.5 s.
    static let nearlyAnEndPause = 0.85
    /// Well past where the pace puts the ayah's end (`wellPastTheEnd`), a pause this long
    /// ends it whatever the reciter's end pause: Alafasy's are 0.8 to 4.8 s on al-Mulk (2.9 s,
    /// as learnt), and his 0.81 s one at the 3rd's end (140 to 180% of the way), taken for a
    /// breath, left the card 2.5 s late.
    static let longestBreath = 0.6
    /// Heard at an ayah's last word, a pause shorter than this share of the reciter's end
    /// pause (0.35 to 0.6 s) is the word drawn out, dipping, not its end: Husary's 0.4 s dip
    /// in al-Mulk 5's "السعير" (his end pause 2.9 s) ran the card into the 6th before he'd
    /// finished the word.
    static let lastWordDip = 0.3
    /// The seconds of voice past 1.5 times the pace before the card runs on without a pause,
    /// the ayah's last word drawn out (see `predicted`).
    static let lastWordDrawnOut: TimeInterval = 3
    /// With a word or two left, the seconds of voice a pause past its pace has to be on, the
    /// last word drawn out, before a short one ends the ayah (see `endOfAyah`).
    static let lastWordDrawnOutBy: TimeInterval = 1.5
    /// With a word or so left, after a short pause, the seconds of voice the last word can
    /// take drawn out (2.5 times its pace, within these): Sudais's "كبير" took 1.6 s.
    static let lastWordWindow: ClosedRange<TimeInterval> = 1.2...2.0
    /// Not sooner: Alafasy draws al-Mulk 2's last word out to 150% of the way, and his breaths
    /// before it (1 s at 90%, 0.6 s at 111%) put the card 1.7 and 1.9 s early.
    static let wellPastTheEnd = 1.3

    /// The longest pause taken for a reciter's, between ayahs (see `endOfAyah`).
    static let longestEndPause: TimeInterval = 8

    /// Seconds per word from where the recitation was first heard to the last place heard,
    /// pauses and all (a slow reciter's can be well over the per-word pace's cap), once it's
    /// a few words on.
    public var overallSecondsPerWord: Double? {
        let words = absolute(ayah: ayah, word: word) - absolute(ayah: startAyah, word: startWord)
        guard words >= 6, heardAt > startedAt else { return nil }
        return (heardAt - startedAt) / Double(words)
    }

    /// The word's place in the whole surah.
    public func absolute(ayah: Int, word: Int) -> Int {
        wordCounts.prefix(max(0, ayah - 1)).reduce(0, +) + word
    }

    /// Where the reciter has likely got to by `now`: from the last place heard, at the
    /// reciter's pace, up to 10 s on (6 s before the pace is known), and no further than the
    /// end of the next ayah (of this one, when something else comes between ayahs, or
    /// `holding`: something else has been heard since this ayah).
    public func predicted(at now: TimeInterval, holding: Bool = false) -> (ayah: Int, word: Int) {
        let lead = min(max(0, now - heardAt), paceSamples > 0 ? 10 : 6)
        let next = waitsBetweenAyahs || holding ? min(ayah, wordCounts.count) : min(ayah + 1, wordCounts.count)
        var target = min(absolute(ayah: ayah, word: word) + Int(lead / secondsPerWord),
                         absolute(ayah: next, word: wordCounts[next - 1] - 1))
        var a = 1
        while a < wordCounts.count, target >= wordCounts[a - 1] {
            target -= wordCounts[a - 1]
            a += 1
        }
        return (a, min(target, wordCounts[a - 1] - 1))
    }

    /// A newer heard place: the pace is learnt from how far it is from the last one.
    /// `elapsed`: the time between the two places to learn it from, when it isn't all of it
    /// (only the seconds the reciter's voice was heard, the pauses left out: the card is then
    /// moved on by those too, see `predicted`).
    /// `voicedTotal`: the seconds of voice heard in all by `time` (see `predicted(voiced:)`):
    /// the pace per letter is learnt from it.
    public mutating func heard(ayah newAyah: Int, word newWord: Int, at time: TimeInterval, elapsed: TimeInterval? = nil, voicedTotal: TimeInterval? = nil) {
        learnLetterPace(ayah: newAyah, word: newWord, voicedTotal: voicedTotal)
        let from = absolute(ayah: ayah, word: word), to = absolute(ayah: newAyah, word: newWord)
        if to > from, time - heardAt >= 2, !waitsBetweenAyahs || newAyah == ayah {
            let sample = min(2.5, max(0.35, (elapsed ?? (time - heardAt)) / Double(to - from)))
            secondsPerWord = paceSamples == 0 ? sample : secondsPerWord * 0.7 + sample * 0.3
            paceSamples += 1
        }
        ayah = newAyah
        word = newWord
        heardAt = time
    }

    /// The seconds of voice heard in all when the place it was first found at was recited:
    /// the first place the pace per letter is learnt from.
    public mutating func seedVoiced(_ voicedTotal: TimeInterval) {
        guard voicedPlaces.isEmpty else { return }
        voicedPlaces = [VoicedPlace(letter: letterPlace(ayah: ayah, word: word), voiced: voicedTotal)]
    }

    /// The pace per letter, from the earliest place heard of the last few, 8 letters back or
    /// more, taken together with the usual pace as if over 40 letters (a word's time is known
    /// to a second or so: close places alone can be far off). Going back (a repeat) starts it
    /// over; with something else said between ayahs, only places in the same ayah count.
    private mutating func learnLetterPace(ayah newAyah: Int, word newWord: Int, voicedTotal: TimeInterval?) {
        guard let voicedTotal else { return }
        let place = VoicedPlace(letter: letterPlace(ayah: newAyah, word: newWord), voiced: voicedTotal)
        if let last = voicedPlaces.last, place.letter < last.letter || place.voiced < last.voiced {
            voicedPlaces = []
        }
        if waitsBetweenAyahs, newAyah != ayah { voicedPlaces = [] }
        voicedPlaces.append(place)
        voicedPlaces = Array(voicedPlaces.suffix(12))
        guard let from = voicedPlaces.first else { return }
        learnPace(from: from, to: place)
    }

    private mutating func learnPace(from: VoicedPlace, to place: VoicedPlace) {
        guard place.letter - from.letter >= 8, place.voiced > from.voiced else { return }
        let prior = 40.0
        let pace = (Self.usualSecondsPerLetter * prior + place.voiced - from.voiced) / (prior + Double(place.letter - from.letter))
        secondsPerLetter = min(0.4, max(0.04, pace))
        heardSecondsPerLetter = (place.voiced - from.voiced) / Double(place.letter - from.letter)
    }

    /// The pace per letter as heard, the usual one not counted in (see `learnPace`).
    public private(set) var heardSecondsPerLetter: Double?

    /// How much slower than the pace learnt this reciter likely is: the usual pace counted in
    /// pulls a slow reciter's toward Alafasy's (Husary's learnt at 0.274 s a letter, heard at
    /// 0.33, 0.36 in al-Mulk 2 in all). As heard, when slower, up to half as slow again; a
    /// quicker reciter's is taken as learnt. Only to wait longer: for a pause at a mark, or
    /// before running on without one.
    var slower: Double {
        guard let heard = heardSecondsPerLetter, let learnt = secondsPerLetter, learnt > 0 else { return 1 }
        return min(Self.slowerAtMost, max(1, heard / learnt))
    }
    static let slowerAtMost = 1.5

    /// The pace from the words the place was found by, before any is learnt: their first at
    /// `ayah`:`word`, `voiced` seconds of voice in all when it was heard, and `voicedNow` when
    /// the place's word was. (Husary's al-Mulk 3, found from 6 words over 7 s, went on at the
    /// usual 0.2 s a letter, half his, and the card crossed to the 4th 9.8 s early.)
    public mutating func seedPace(fromAyah firstAyah: Int, word firstWord: Int, voiced: TimeInterval, voicedNow: TimeInterval) {
        guard secondsPerLetter == nil else { return }
        let first = VoicedPlace(letter: letterPlace(ayah: firstAyah, word: firstWord), voiced: voiced)
        let here = VoicedPlace(letter: letterPlace(ayah: ayah, word: word), voiced: voicedNow)
        guard here.letter > first.letter else { return }
        voicedPlaces = [first, here]
        learnPace(from: first, to: here)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
