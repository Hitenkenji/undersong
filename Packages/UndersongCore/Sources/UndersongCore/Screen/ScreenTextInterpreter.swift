import Foundation

/// Makes sense of the text screen reading finds (see the broadcast extension): which
/// line is the video's title, and which lines are captions appearing as the song plays.
/// Pure logic, so it can be tested without a screen.
public struct ScreenTextInterpreter: Sendable {
    public struct Item: Equatable, Sendable {
        public var text: String
        /// Normalised position, origin top-left.
        public var x, y, w, h: Double
        public init(text: String, x: Double, y: Double, w: Double, h: Double) {
            self.text = text; self.x = x; self.y = y; self.w = w; self.h = h
        }
    }

    public struct Reading: Equatable, Sendable {
        /// The video title, once it has been seen on two readings in a row.
        public var title: String?
        /// Text that just appeared anywhere (used only to line lyrics up; random text
        /// simply doesn't match).
        public var newLines: [String]
        /// New text where video captions sit: centred, inside the player. Safe to show
        /// as lyrics when nothing better exists.
        public var captions: [String] = []
        /// An ad is showing ("Ad · 0:15", "Skip ad", "Sponsored"): its title, text and
        /// sound aren't the song's.
        public var isAd = false
        /// The player's elapsed time when its controls show ("1:23 / 4:56"), in seconds.
        public var playerTime: TimeInterval?
        /// The video's length from the same label ("4:56"), in seconds.
        public var playerDuration: TimeInterval?
        /// The uploader's channel under the title ("@farooqgotaudio", or the name beside its
        /// subscriber count): it finds the exact upload when the title is cut short.
        public var channel: String?
    }

    /// "@farooqgotaudio 1.2M views 2y ago …more" → "farooqgotaudio";
    /// "FarooqGotAudio 45.2K subscribers" → "FarooqGotAudio".
    public static func channel(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let r = t.range(of: #"^@[\w.\-]{3,40}"#, options: .regularExpression) {
            return String(t[r].dropFirst())
        }
        if let r = t.range(of: #"\s+\d[\d.,]*\s*[KMB]?\s+subscribers\b.*$"#, options: [.regularExpression, .caseInsensitive]) {
            let name = t[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            if name.count >= 3, name.count <= 40, !name.contains("•") { return name }
        }
        return nil
    }

    /// "1:23 / 4:56" → 83.
    public static func playerTime(in text: String) -> TimeInterval? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.range(of: #"^(\d{1,2}:)?\d{1,2}:\d{2}\s*/\s*(\d{1,2}:)?\d{1,2}:\d{2}$"#, options: .regularExpression) != nil,
              let elapsed = t.split(separator: "/").first else { return nil }
        let parts = elapsed.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Double($0) }
        guard parts.count >= 2 else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// "1:23 / 4:56" → 296.
    public static func playerDuration(in text: String) -> TimeInterval? {
        guard playerTime(in: text) != nil, let total = text.split(separator: "/").last else { return nil }
        let parts = total.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Double($0) }
        guard parts.count >= 2 else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    private var previousTexts: Set<String> = []
    private var olderTexts: Set<String> = []
    private var lastTitleGuess: String?

    public init() {}

    static let uiWords = try! NSRegularExpression(
        pattern: #"\b(views?|ago|subscribe[sd]?|subscribers|likes?|comments?|share|download|clip|save|remix|shorts|thanks|join|live chat|up next|autoplay|playlist|mix|home|library|you|explore|search|skip|ad|sponsored|most replayed|replayed|price drop|in this video|hearing devices|history)\b|\d+(\.\d+)?\s?[KMB]\b|•|@\w+"#,
        options: [.caseInsensitive])

    /// Text that can't be a video's title. Narrower than `uiWords`: titles often say
    /// "Remix", "Mix", "Live", "Clip" or "You", which are also YouTube's buttons and chips.
    /// A name ending in a position ("Bollywood farooq 1/19") is the playlist panel's header.
    static let notTitleWords = try! NSRegularExpression(
        pattern: #"\b(views?|ago|subscribe[sd]?|subscribers|comments?|shorts|live chat|up next|autoplay|sponsored|most replayed|price drop|in this video|hearing devices|free trial|try (it )?free)\b|\bfor \d+ (days?|weeks?|months?)\b|^\d+(\.\d+)?\s?[KMB]\b|•|@\w+|\s\d{1,3}\s*/\s*\d{1,4}\s*$|^\s*\d{1,2}(:\d{2}){1,2}\s*/\s*\d{1,2}(:\d{2}){1,2}"#,
        options: [.caseInsensitive])

    static let adMarkers = try! NSRegularExpression(
        pattern: #"^(ad|ads|sponsored|skip|skip ad|skip ads|visit advertiser|visit site|ad\s*\d+\s*of\s*\d+)$|^(ad|sponsored)\s*[·•:|]|^ad\s+\d{1,2}:\d{2}$|^skip\s*(ad|ads)?\s*[›>▶]"#,
        options: [.caseInsensitive])

    static let playingAdMarkers = try! NSRegularExpression(
        pattern: #"^skip\b|visit (advertiser|site)|^(ad|ads|sponsored)\b.*(\d:\d{2}|\d+\s*of\s*\d+)"#,
        options: [.caseInsensitive])

    /// Labels only an ad that's playing in the video shows: "Skip ad", "Ad · 0:15",
    /// "Sponsored · 1 of 2", "Visit advertiser". A bare "Ad" or "Sponsored" also marks
    /// banners and promoted videos around a song that's playing.
    public static func isPlayingAdMarker(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return playingAdMarkers.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// YouTube's ad labels: "Ad", "Ad · 0:15", "Ad 1 of 2", "Sponsored", "Skip ad".
    public static func isAdMarker(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return adMarkers.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// The line under a YouTube title: views, age, or the channel's Subscribe row.
    static func isVideoInfoLine(_ text: String) -> Bool {
        // Newer YouTube puts the channel's handle first: "@RedlineBasss 2.1M views 1y ago …more".
        text.range(of: #"\b\d[\d.,]*\s*[KMB]?\s+views?\b|\b\d+\s*(second|minute|hour|day|week|month|year)s?\s+ago\b|^subscribe$|\bsubscribers\b|^@[\w.\-]{3,}"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The header of YouTube's comments sheet.
    static func isCommentsHeader(_ text: String) -> Bool {
        text.range(of: #"^comments\b|^add a comment"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// YouTube's buttons and labels around the video ("In this video ›", "Up next",
    /// "Subscribe"), which sit where captions do: never lyrics.
    public static func isPlayerChrome(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ">›»<‹«•·.…")))
        if t.range(of: #"\b(in this video|up next|live chat|most replayed|autoplay is (on|off)|tap to unmute|skip ad|sponsored|subscribers?|views?|\d+\s*(second|minute|hour|day|week|month|year)s? ago)\b"#,
                   options: .regularExpression) != nil { return true }
        return t.range(of: #"^(products|music|songs|places|people)?\s*(comments?|subscribe[d]?|join|share|save|download|clip|remix|thanks|like|dislike|more|show more|less|cc|hd|settings|quality|captions?|playback speed)$"#,
                       options: .regularExpression) != nil
    }

    static func isUI(_ text: String) -> Bool {
        uiWords.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            || text.range(of: #"^\d{1,2}:\d{2}(\s*/\s*\d{1,2}:\d{2})?$"#, options: .regularExpression) != nil
    }

    /// Feed one reading. `ignoring` is text Undersong itself is showing (its floating
    /// window can appear in the screen recording), compared after normalising.
    /// Captions are centred in the lower part of the video: the top third of the screen
    /// in portrait (player above the title), the bottom of the screen in landscape.
    public static func isCaptionPlace(_ item: Item, landscape: Bool) -> Bool {
        let centre = item.x + item.w / 2
        guard abs(centre - 0.5) < 0.18 else { return false }
        return landscape ? (item.y > 0.6 && item.y < 0.97) : (item.y > 0.04 && item.y < 0.34)
    }

    public mutating func read(_ items: [Item], ignoring own: [String] = [], landscape: Bool = false) -> Reading {
        let ownKeys = Set(own.map(TextNormalizer.normalize).filter { !$0.isEmpty })
        let isOwn: (String) -> Bool = { text in
            let key = TextNormalizer.normalize(text)
            return ownKeys.contains(key) || ownKeys.contains { !$0.isEmpty && ($0.contains(key) && key.count >= 8 || key.contains($0) && $0.count >= 8) }
        }
        // A title whose Hindi or Urdu part the reader couldn't read ("aR fea, fecur | Baazigar
        // O Baazigar - 4K | Shahrukh Khan"): keep the parts it did read.
        let usable = items.filter { !isOwn($0.text) }.map { item -> Item in
            guard let kept = Self.readablePartsOfTitle(item.text) else { return item }
            var item = item
            item.text = kept
            return item
        }

        // During an ad nothing on screen is about the song: forget the title guess too.
        // Only labels on the video itself count: "Sponsored" cards and promoted videos
        // below the player show while the song plays.
        let inPlayer: (Item) -> Bool = { landscape || $0.y + $0.h < 0.36 }
        if usable.contains(where: { Self.isAdMarker($0.text) && Self.isPlayingAdMarker($0.text) && inPlayer($0) }) {
            lastTitleGuess = nil
            return Reading(title: nil, newLines: [], captions: [], isAd: true)
        }

        // Title: the largest multi-word text in the middle band (below the player in
        // portrait), merged with the line under it when the title wraps.
        var title: String?
        let titleLike: (Item) -> Bool = { item in
            item.text.split(separator: " ").count >= 2 && item.text.count <= 150
                // "S >": a scrap of a line, not a title.
                && item.text.filter(\.isLetter).count >= 3
                && Self.notTitleWords.firstMatch(in: item.text, range: NSRange(item.text.startIndex..., in: item.text)) == nil
                && !Self.looksGarbledTitle(item.text)
        }
        let band: [Item]
        let anchor = landscape ? nil : usable.filter({ $0.y > 0.28 && $0.y < 0.55 && Self.isVideoInfoLine($0.text) }).min(by: { $0.y < $1.y })
        let commentsHeader = landscape ? nil : usable.filter({ $0.y > 0.26 && $0.y < 0.5 && Self.isCommentsHeader($0.text) }).min(by: { $0.y < $1.y })
        if let commentsHeader, commentsHeader.y < (anchor?.y ?? 1) {
            // YouTube's comments sheet covers the title (its "3 days ago" lines are
            // comments, not the video's): nothing there names the song.
            band = []
        } else if let anchor {
            // YouTube under the player: the title is the row just above "1.2M views · 3y
            // ago" / the channel's Subscribe line. Comments further down are not titles.
            band = usable.filter { $0.y > 0.26 && $0.y < anchor.y && anchor.y - $0.y < 0.1 && titleLike($0) }
        } else {
            // Big words in the video picture ("SLOWED & REVERB") aren't its title.
            band = usable.filter { $0.y > 0.12 && $0.y < 0.62 && titleLike($0) && !(Self.isCaptionPlace($0, landscape: false) && $0.y + $0.h < 0.3) }
        }
        if let biggest = band.max(by: { $0.h < $1.h }) {
            let heights = usable.map(\.h).sorted()
            let median = heights.isEmpty ? 0 : heights[heights.count / 2]
            // Just above the video's info line, the row is the title whatever its size
            // (a big comment further down can lift the median past it).
            if anchor != nil || biggest.h >= median * 1.15 {
                var text = biggest.text
                if let wrap = band.first(where: { $0 != biggest && abs($0.h - biggest.h) < biggest.h * 0.2
                                                  && $0.y > biggest.y && $0.y - (biggest.y + biggest.h) < biggest.h * 0.8
                                                  && abs($0.x - biggest.x) < 0.05 }) {
                    text += " " + wrap.text
                }
                title = text
            }
        }
        // Read twice the same to count, unless it sits right above the video's "views · ago"
        // line: there it's the title at once (a second or more sooner).
        let confirmedTitle = (title != nil && (title == lastTitleGuess || anchor != nil)) ? title : nil
        lastTitleGuess = title

        // New text: not on screen in the last two readings, not UI chrome, not the title.
        let texts = usable.map(\.text)
        let fresh = texts.filter { text in
            !previousTexts.contains(text) && !olderTexts.contains(text) && !Self.isUI(text)
                && text != title && text.split(separator: " ").count >= 2 && !Self.looksGarbled(text)
        }
        olderTexts = previousTexts
        previousTexts = Set(texts)
        let freshSet = Set(fresh)
        let captions = usable.filter { freshSet.contains($0.text) && Self.isCaptionPlace($0, landscape: landscape) }.map(\.text)
        let label = usable.first { Self.playerTime(in: $0.text) != nil }?.text
        // The channel sits just under the title, before the comments.
        let channel = landscape ? nil : usable.filter { $0.y > 0.26 && $0.y < 0.62 }.sorted { $0.y < $1.y }
            .lazy.compactMap { Self.channel(in: $0.text) }.first
        return Reading(title: confirmedTitle, newLines: fresh, captions: captions,
                       playerTime: label.flatMap(Self.playerTime(in:)), playerDuration: label.flatMap(Self.playerDuration(in:)),
                       channel: channel)
    }

    static let englishWords: Set<String> = [
        "the", "you", "i", "me", "my", "your", "is", "are", "am", "and", "to", "of", "in", "a", "it", "be", "will",
        "my", "love", "heart", "with", "for", "this", "that", "what", "when", "we", "not", "don't", "can", "without",
        "all", "so", "on", "there", "here", "be", "was", "have", "who", "how", "now", "never", "always",
    ]

    /// Text the iPhone's reader couldn't really read: captions in a script it doesn't know
    /// (Hindi in Devanagari) come out as "TaeR a", "AT Hye faa", "Ba бN đак а Ik à". Never
    /// show or translate these.
    /// A title misread by the iPhone's text reader. Lighter than `looksGarbled`: titles have
    /// numbers ("4K", "Pt. 2"), names in mixed case, and are often cut short mid-bracket.
    /// The readable parts of a title split by "|", when another part is misread or in
    /// letters the reader doesn't know; nil when nothing needs dropping.
    public static func readablePartsOfTitle(_ text: String) -> String? {
        let parts = text.components(separatedBy: CharacterSet(charactersIn: "|｜")).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return nil }
        let kept = parts.filter { part in
            part.filter(\.isLetter).count >= 3 && !looksGarbledTitle(part)
                && (Script.detect(in: part) != .latin || !looksGarbled(part.replacingOccurrences(of: #"\b(4K|8K|HD|1080p|720p|2160p|\d+)\b"#, with: "", options: [.regularExpression, .caseInsensitive])))
        }
        guard kept.count < parts.filter({ !$0.isEmpty }).count, let first = kept.first, first.split(separator: " ").count >= 2 else { return nil }
        return kept.joined(separator: " | ")
    }

    public static func looksGarbledTitle(_ text: String) -> Bool {
        var t = text
        if let open = t.range(of: #"[\(\[][^\)\]]*$"#, options: .regularExpression) { t.removeSubrange(open) }
        var latin = 0, cyrillic = 0
        for scalar in t.unicodeScalars where scalar.properties.isAlphabetic {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0x00C0...0x024F, 0x1E00...0x1EFF: latin += 1
            case 0x0400...0x04FF: cyrillic += 1
            default: break
            }
        }
        if latin > 0, cyrillic > 0 { return true }
        if t.contains(where: { $0.isLetter && !$0.isASCII && $0.unicodeScalars.first.map({ (0x00C0...0x024F).contains($0.value) || (0x1E00...0x1EFF).contains($0.value) }) == true
                                && !Self.usedAccents.contains(String($0).lowercased()) }) { return true }
        let tokens = t.split(whereSeparator: { !$0.isLetter })
        if tokens.count >= 3, tokens.allSatisfy({ $0.count <= 2 }), Set(tokens.map { $0.lowercased() }).count <= 2 { return true }
        return false
    }

    public static func looksGarbled(_ text: String) -> Bool {
        var latin = 0, cyrillic = 0, accented = 0, letters = 0
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            letters += 1
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            case 0x00C0...0x024F, 0x1E00...0x1EFF: latin += 1; accented += 1
            case 0x0400...0x04FF: cyrillic += 1
            default: break
            }
        }
        guard letters > 0 else { return false }
        // Latin and Cyrillic letters mixed in one line.
        if latin > 0, cyrillic > 0 { return true }
        // Accented letters no song language here uses ("ș", "Ř", "Ì", "ề").
        if text.contains(where: { $0.isLetter && !$0.isASCII && $0.unicodeScalars.first.map({ (0x00C0...0x024F).contains($0.value) || (0x1E00...0x1EFF).contains($0.value) }) == true
                                   && !Self.usedAccents.contains(String($0).lowercased()) }) { return true }
        // Brackets left open or closed alone: "Kia] [ ai] faci", "G Ki) Ha".
        let opens = text.filter { "([{".contains($0) }.count, closes = text.filter { ")]}".contains($0) }.count
        if opens != closes { return true }
        // Letters and numbers jumbled: "XF 4434", "4 ac", "151 ề". Lyrics rarely have digits.
        let digits = text.filter(\.isNumber).count
        if digits > 0, letters > 0, digits * 2 >= letters || text.split(separator: " ").contains(where: { $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter) }) { return true }
        // The same tiny fragment over and over: "ER ER ER", "AR ER ER".
        let tokens = text.split(whereSeparator: { !$0.isLetter })
        if tokens.count >= 3, tokens.allSatisfy({ $0.count <= 2 }), Set(tokens.map { $0.lowercased() }).count <= 2 { return true }
        // Vietnamese-style stacked accents ("ề", "đ") in a line that isn't mostly accented
        // (romanised Hindi and Urdu captions are plain ASCII, or a few macrons).
        if text.unicodeScalars.contains(where: { (0x1EA0...0x1EF9).contains($0.value) || $0.value == 0x0111 }), accented * 3 < latin { return true }
        // Capitals in the middle of words: "TaeR", "faeR", "yEh", "aRa", "auRa".
        let words = text.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 2 }
        guard words.count >= 1 else { return false }
        let oddCaps = words.filter { word in
            word.dropFirst().contains(where: \.isUppercase) && !word.allSatisfy(\.isUppercase)
        }.count
        // Short words are normal in Hindi and Urdu ("Kal ho na ho"), so they don't count.
        return oddCaps >= 1 && oddCaps * 4 >= words.count
    }

    /// Whether a caption line can be trusted as the words being sung, for a song in
    /// `language`. Captions in a song's own non-Latin script (Hindi in Devanagari) are
    /// readable when the text reader really read that script. Latin-letter captions for
    /// such a song are usually the reader misreading that script ("En at far À ER"), so
    /// they must be English or recognisably romanised Hindi or Urdu.
    public static func isReadableCaption(_ text: String, language: SongLanguage?) -> Bool {
        guard !looksGarbled(text), !isPlayerChrome(text) else { return false }
        let script = Script.detect(in: text)
        // A lone short word ("له") is a speck the reader picked up, not a caption.
        if script != .latin { return TextNormalizer.tokens(text).count >= 2 || text.filter(\.isLetter).count >= 5 }
        let words = TextNormalizer.tokens(text)
        guard words.count >= 2 else { return false }
        // A Latin-script song: Vision reads Latin letters well.
        if let language, language.script == .latin { return true }
        if looksEnglish(text) { return true }
        let known = words.filter { romanisedWords.contains($0) }.count
        return Double(known) / Double(words.count) >= 0.3
    }

    /// The commonest words of Hindi, Urdu and Punjabi songs as they're spelled in English
    /// letters, for telling real romanised captions from misread ones.
    static let romanisedWords: Set<String> = [
        "main", "mein", "mai", "hai", "hain", "hae", "kehta", "kehte", "kehti", "ho", "hoon", "hu", "tu", "tum", "tera", "teri", "tere", "mera", "meri", "mere",
        "dil", "pyaar", "pyar", "ishq", "jaan", "yaar", "na", "nahi", "nahin", "kya", "ki", "ka", "ke", "ko", "se", "ye", "yeh",
        "wo", "woh", "aur", "bhi", "hum", "ham", "mujhe", "tujhe", "mujhko", "tujhko", "kar", "karo", "kare", "karu", "hua",
        "re", "aa", "ja", "jaa", "de", "do", "le", "lo", "haan", "sab", "koi", "kahin", "kabhi", "phir", "fir", "ab", "jab",
        "tab", "raat", "din", "baat", "saath", "sath", "pal", "aankh", "aankhen", "ankhiyan", "nazar", "sapne", "sapna",
        "zindagi", "duniya", "mohabbat", "chaand", "chand", "rang", "dard", "jaana", "jana", "sanam", "saajan", "piya",
        "balam", "gori", "dekho", "dekha", "suno", "kaha", "tha", "thi", "the", "gaya", "gayi", "rahe", "raha", "rahi",
        "hoga", "hogi", "kaise", "kyun", "kyon", "kahan", "yahan", "wahan", "apna", "apni", "apne", "sang", "bina", "bin",
        "liye", "laga", "lage", "lagi", "aaja", "mahi", "mahiya", "soniye", "sohniye", "ve", "tainu", "menu", "mainu", "nu",
        "da", "di", "haare", "haara", "hare", "dil", "dhadkan", "khuda", "rab", "ji", "jee", "jiya", "jiye", "pe", "par",
        "mohe", "tose", "tohe", "sajna", "sajan", "baby", "oh", "ooh", "hey", "aaye", "aayi", "aaya", "gaye", "chal", "chalo",
        "nachle", "nach", "naina", "nain", "mann", "man", "dilbar", "dilruba", "shaam", "subah", "pehli", "pehla", "baar",
        "waar", "ek", "do", "teen", "kuch", "kuchh", "bas", "sirf", "hi", "to", "toh", "ne", "tak", "ya", "agar", "magar",
    ]

    /// Accented letters the song languages use when written in Latin letters: Spanish,
    /// French, Portuguese, Turkish, and learner spellings of Hindi and Urdu.
    static let usedAccents: Set<String> = Set("áéíóúñüàâçèêëîïôûùÿœãõğışöāīūṅṇṭḍṛṣśḥṃ".map(String.init))

    /// True for English sentences (YouTube's auto-translated captions), false for
    /// romanised Hindi/Urdu, which share the alphabet but not these words.
    public static func looksEnglish(_ text: String) -> Bool {
        let words = TextNormalizer.tokens(text)
        guard words.count >= 3 else { return false }
        let hits = words.filter { englishWords.contains($0) }.count
        // At least two: a lone "a" (often a misread "à") isn't English.
        return hits >= 2 && Double(hits) / Double(words.count) >= 0.3
    }
}
