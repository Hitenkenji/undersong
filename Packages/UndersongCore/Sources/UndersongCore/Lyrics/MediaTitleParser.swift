import Foundation

/// Turns a video or post title ("Main Hoon Na - Full Song | Shah Rukh Khan | Sonu Nigam",
/// "Bollywood Mashup 2024 | Kesariya x Tum Hi Ho x Raataan Lambiyan") into songs to look
/// up. Used by Share to Undersong, the Safari extension and on-screen title reading.
public enum MediaTitleParser {
    public struct Result: Equatable, Sendable {
        /// Best guesses for the song, most likely first. Artist may be empty.
        public var candidates: [SongIdentity]
        /// For mashups and medleys: the songs named in the title, in order.
        public var mashupSongs: [String]
        public var isMashup: Bool { !mashupSongs.isEmpty }
    }

    static let noise: [String] = [
        // Vocals-only versions (music taken out, the singing kept): same song, same lyrics.
        "vocals only", "vocal only", "only vocals", "voice only", "without music", "no music", "music removed",
        "without instruments", "no instruments", "acapella", "a cappella", "acappella", "isolated vocals",
        "official music video", "official video", "music video", "60fps", "30fps", "8k video", "8k", "hdr", "official audio", "official lyric video", "official lyrical video",
        "full video song", "full video", "full song", "video song", "lyrical video", "lyric video", "lyrical", "lyrics",
        "with lyrics", "audio song", "full audio", "audio", "hd video", "hd", "4k", "1080p", "remastered", "song",
        "new song", "latest song", "hindi song", "bollywood song", "punjabi song", "romantic song", "- youtube",
        "youtube", "tiktok", "reels", "shorts", "#shorts", "jukebox", "unplugged", "cover", "slowed and reverb",
        "slowed + reverb", "slowed reverb", "sped up", "lofi", "lo-fi", "official mv", "m/v", "mv", "official m/v",
        "music video (official)", "official performance video", "performance video", "dance practice",
    ]

    public static let mashupWords = ["mashup", "medley", "mash-up", "mash up", "megamix", "nonstop", "non-stop", "non stop",
                                     "jukebox", "back to back", "back2back", "songs collection", "hits collection"]

    public static func parse(_ raw: String) -> Result {
        var text = raw.replacingOccurrences(of: "\n", with: " ")
        // Drop emoji, hashtags and bracketed extras: "(From \"Main Hoon Na\")" keeps its film for later.
        text = String(text.unicodeScalars.filter { !($0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x2000) })
        text = text.replacingOccurrences(of: #"#\S+"#, with: " ", options: .regularExpression)
        let film = LRCLIBClient.filmName(text)
        text = text.replacingOccurrences(of: #"\[[^\]]*\]|\{[^}]*\}"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\((?:[^()]*(?:official|video|audio|lyric|from|feat|ft\.|hd|4k|remaster|remix|mix|edit|bootleg|rework|flip|reprise|cover|bass|dj\b|8d|slowed|reverb|sped|lo-?fi|nightcore|vocals?|voice|without music|no music|acapp?ella|a cappella|instrumental|karaoke|unplugged|acoustic)[^()]*)\)"#,
                                         // A separator, not a space: "(Official Video) Falguni Pathak" is
                                         // the singer after the song, not more of its name.
                                         with: " | ", options: [.regularExpression, .caseInsensitive])
        // "Teri Meri Prem Kahani (Vocals Only )...": the screen's cut-off dots.
        let cutShort = text.range(of: #"(\.{2,}|…)\s*$"#, options: .regularExpression) != nil
        text = text.replacingOccurrences(of: #"\s*(\.{2,}|…)\s*$"#, with: "", options: .regularExpression)
        // A title cut short on screen: "Peli Waar ft. Imran Khan (Slowed & Rev(e" ends in a bracket never closed.
        if let open = text.range(of: #"[\(\[][^\)\]]*$"#, options: .regularExpression) { text.removeSubrange(open) }
        // "Hai Mera Dil 2.0", "Kesariya v2": an uploader's version number, not the song's name.
        text = text.replacingOccurrences(of: #"\s+(\d\.0|v\d{1,2})(?=\s|$|[|(\[\-–—:])"#, with: " ", options: [.regularExpression, .caseInsensitive])
        // "Peli Waar ft. Imran Khan": the featured singer isn't part of the song's name.
        text = text.replacingOccurrences(of: #"\s+(ft\.?|feat\.?|featuring)\s+[^|•–—:\-]+"#, with: " ", options: [.regularExpression, .caseInsensitive])

        var parts = text
            .replacingOccurrences(of: "｜", with: "|")
            // "Dil Ne Yeh Kaha Hain Dil Se -HD": a dash before a tag, missing its space.
            .replacingOccurrences(of: #"\s-(?=[A-Za-z0-9])"#, with: " - ", options: .regularExpression)
            // "||" read off the screen as "II": "Dil Kehta Hai II Banger".
            .replacingOccurrences(of: #"\s(II|ll|Il|lI)\s"#, with: " | ", options: .regularExpression)
            // A single "|" read as "I" after a closing quote: 'Haare Haare" I Juh Beats'.
            .replacingOccurrences(of: #"["”’')\]]\s+[Il]\s+"#, with: " | ", options: .regularExpression)
            // A stray quote left at a word's end is the reader's, not the title's.
            .replacingOccurrences(of: #"(?<=\w)["”]"#, with: "", options: .regularExpression)
            // "।", the Hindi full stop, is how the reader sees a "|" after Hindi letters.
            .components(separatedBy: CharacterSet(charactersIn: "|•–—:।"))
            .flatMap { $0.components(separatedBy: " - ") }
            .map(clean)
            .filter { !$0.isEmpty }
        // "बाज़ीगर मैं बाज़ीगर, दिलवालों का मैं दिलबर | Baa…": the part the screen cut off
        // names nothing ("Baa", "Baaz"); the parts before it are whole.
        if cutShort, parts.count >= 2 { parts.removeLast() }

        let lower = raw.lowercased()
        if mashupWords.contains(where: lower.contains) {
            let songs = parts
                .filter { part in !mashupWords.contains(where: part.lowercased().contains) }
                .flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ",/+×")) }
                .flatMap { $0.components(separatedBy: " x ") }
                .flatMap { $0.components(separatedBy: " X ") }
                .map(clean)
                .filter { $0.count >= 3 && !$0.allSatisfy(\.isNumber) && !isYearOrNoise($0) }
            return Result(candidates: songs.map { SongIdentity(title: $0, artist: "") }, mashupSongs: Array(songs.prefix(12)))
        }

        // "Hae Mera Dil X Dil Kehta Hai || Banger": two songs blended, with no "mashup" said.
        // Only when both sides read as Hindi or Punjabi song names: "Badshah x Aastha Gill"
        // is two singers.
        for part in parts {
            let pieces = part.components(separatedBy: CharacterSet(charactersIn: "×"))
                .flatMap { $0.components(separatedBy: " x ") }
                .flatMap { $0.components(separatedBy: " X ") }
                .map(clean)
                .filter { !$0.isEmpty }
            if pieces.count >= 2,
               pieces.allSatisfy({ songWords($0).count >= 2 && LRCLIBClient.namesHindustaniSong($0) }) {
                return Result(candidates: pieces.map { SongIdentity(title: $0, artist: "") }, mashupSongs: Array(pieces.prefix(12)))
            }
        }

        guard var first = parts.first else { return Result(candidates: [], mashupSongs: []) }
        var rest = Array(parts.dropFirst())
        // "बाज़ीगर मैं बाज़ीगर, दिलवालों का मैं दिलबर | Baazigar O Baazigar - 4K": a first
        // line in Hindi letters, then the song's usual name in English letters, which is
        // what lyric sites file it under. Go by that, keeping the Hindi line to try later.
        if Script.detect(in: first) != .latin,
           let latin = rest.firstIndex(where: { Script.detect(in: $0) == .latin && namesASong($0) && !isYearOrNoise($0) }) {
            let named = rest.remove(at: latin)
            rest.append(first)
            first = named
        }
        var candidates: [SongIdentity] = []
        func add(_ title: String, _ artist: String) {
            // A genre tag ("Hip Hop", "Trap") is neither a song nor its singer.
            let artist = namesASong(artist) ? artist : ""
            let identity = SongIdentity(title: title, artist: artist)
            // "G" from "vocals only G": a single letter names nothing.
            guard title.filter(\.isLetter).count >= 2 || title.unicodeScalars.contains(where: TextNormalizer.isCJK), namesASong(title) else { return }
            if !candidates.contains(identity) { candidates.append(identity) }
        }
        // "BTS (방탄소년단) 'Dynamite' Official MV", "米津玄師「Lemon」": the song in quotes,
        // its artist before them.
        if let quoted = quotedSong(text) {
            add(quoted.title, quoted.artist)
            add(quoted.title, "")
        }
        // "Haare Haare (Hum To Dil Se Haare)": the bracketed second name narrows the search
        // to copies spelt with it. The name alone finds those and the rest.
        let bare = first.replacingOccurrences(of: #"\s*\([^()]*\)?"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if bare != first, bare.filter(\.isLetter).count >= 4, namesASong(bare) {
            for other in rest.prefix(2) { add(bare, other) }
            add(bare, "")
        }
        // "Title | Film | Singer": try the title with each other part as the artist.
        for other in rest.prefix(3) { add(first, other) }
        // "Artist - Title": the other way round.
        // Only for a dash before any "|": in "Guzarish | Ghajini | Hip Hop" the second part is
        // the film, never the song.
        let beforeBar = text.components(separatedBy: CharacterSet(charactersIn: "|｜•")).first ?? text
        if let second = rest.first, Script.detect(in: second) == .latin,
           beforeBar.contains(" - ") || beforeBar.contains(" – ") || beforeBar.contains(" — ") {
            add(second, first)
        }
        add(first, "")
        if let film, film.lowercased() != first.lowercased() { add(first, film) }
        return Result(candidates: candidates, mashupSongs: [])
    }

    /// Words that describe a version or upload, never a song: "VOCALS ONLY", "ACAPELLA",
    /// "Slowed & Reverb", "Official Lyric Video".
    static let labelWords: Set<String> = [
        "vocals", "vocal", "voice", "only", "acapella", "acappella", "cappella", "capella", "a", "music", "without", "no",
        "instrumental", "instrumentals", "karaoke", "slowed", "reverb", "sped", "up", "lofi", "lo", "fi", "nightcore", "8d",
        "remix", "mix", "edit", "version", "cover", "bass", "boosted", "official", "video", "audio", "lyric", "lyrics",
        "lyrical", "full", "song", "songs", "hd", "4k", "1080p", "remastered", "new", "latest", "the", "and", "with",
        "isolated", "removed", "studio", "live", "unplugged", "acoustic", "status", "whatsapp", "shorts", "reels",
        // Genre tags uploaders add: "Banger || Hip Hop || Trap".
        "banger", "bangers", "hip", "hop", "hiphop", "trap", "edm", "drill", "phonk", "dance", "party", "club", "beats",
        "beat", "type", "dj", "rap", "bollywood", "punjabi", "desi", "vibes", "vibe", "ii",
    ]

    /// The words of a title that could name a song: version labels and their misreadings
    /// ("JACAPELLA", "VOCALSIONLY") left out.
    public static func songWords(_ title: String) -> [String] {
        TextNormalizer.tokens(title).filter { word in
            (word.count >= 2 || word.unicodeScalars.contains(where: TextNormalizer.isCJK)) && !labelWords.contains(word) && !word.contains("capel") && !word.contains("capell")
                && !word.hasPrefix("vocals") && !word.hasSuffix("only") && !word.allSatisfy(\.isNumber)
        }
    }

    /// Whether a title names anything besides the version: "VOCALS ONLY ACAPELLA" doesn't.
    public static func namesASong(_ title: String) -> Bool { !songWords(title).isEmpty }

    static let versionWords = #"remix|re-?mix|mix|edit|bootleg|rework|flip|trap|reprise|cover|unplugged|acoustic|lo-?fi|slowed|reverb|sped up|nightcore|8d|vocals? only|only vocals|voice only|without music|no music|acapp?ella|a cappella|instrumental|karaoke|live|version|refix|club|bass boosted|dj"#

    /// The version a video title names, to show beside the song's own name: "Baadshah O
    /// Baadshah (Farooq Got Audio Remix)" → "Farooq Got Audio Remix". nil for the original.
    public static func versionLabel(_ title: String) -> String? {
        let pattern = #"[\(\[]([^\)\]]*\b(?:"# + versionWords + #")\b[^\)\]]*)[\)\]]"#
        if let r = title.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
            let label = title[r].trimmingCharacters(in: CharacterSet(charactersIn: "()[] "))
            if label.count <= 60, !label.lowercased().hasPrefix("from") { return label }
        }
        // A producer's tag on its own: "Tumhe Jo Maine Dekha (FarooqGotAudio)", often cut
        // short on screen ("(FarooqGotAudio…").
        if let r = title.range(of: producerTag, options: .regularExpression) {
            let label = title[r].trimmingCharacters(in: CharacterSet(charactersIn: "()[] .…"))
            if !label.isEmpty { return label }
        }
        // "Song - DJ X Remix", "Song | Hip Hop/Trap Mix"
        let parts = title.components(separatedBy: CharacterSet(charactersIn: "|｜–—")).flatMap { $0.components(separatedBy: " - ") }
        for part in parts.dropFirst() {
            let p = part.trimmingCharacters(in: .whitespaces)
            if p.count <= 50, p.range(of: #"\b(?:"# + versionWords + #")\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return p }
        }
        return nil
    }

    /// A version whose timeline differs from the original's (a remix rearranges the song),
    /// as opposed to one that keeps it (vocals only, a lyric video, slowed).
    /// A title for an upload played at another speed: "Slowed + Reverb", "Sped Up", "Nightcore".
    public static func changesSpeed(_ title: String) -> Bool {
        title.range(of: #"\b(slowed|slow(ed)?\s*\+?\s*reverb|sped\s*up|speed\s*up|nightcore|daycore|0\.\d{1,2}x)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A talk, not a song: a lecture, sermon, bayan, speech, podcast or interview. Its
    /// description holds credits and search tags, never lyrics.
    public static func isTalk(_ title: String) -> Bool {
        if title.range(of: #"\b(lectures?|sermons?|speech(es)?|khutbah?|khutbat|dars|tafs(ee|i)r|podcast|interview|taqreer|taqrir|majlis|seminar|webinar|q\s*&\s*a|debate)\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // Bayaan is also a band: a bayan is a talk when a scholar's title, or "new" or "full", says so.
        if title.range(of: #"\bbaya{1,2}n\b"#, options: [.regularExpression, .caseInsensitive]) != nil,
           title.range(of: #"\b(mufti|maulana|molana|moulana|mawlana|sheikh|shaykh|shaikh|hazrat|allama|peer|pir|imam|qari|dr|new|full|latest|islamic)\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // Urdu and Hindi: bayan, taqreer, khutba, khitab, dars; bayan, pravachan, bhashan.
        return title.range(of: "بیان|تقریر|خطبہ|خطاب|درس|बयान|प्रवचन|भाषण", options: .regularExpression) != nil
    }

    public static func isRearranged(_ label: String) -> Bool {
        label.range(of: #"\b(remix|re-?mix|mix|edit|bootleg|rework|flip|trap|refix|club|dj|mashup|medley)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
            || label.range(of: #"^[A-Z][a-z0-9]+(?:[A-Z][a-z0-9]*){2,}$"#, options: .regularExpression) != nil
    }

    /// A bracketed name written as one CamelCase word, the way remix producers tag uploads.
    static let producerTag = #"[\(\[]\s*[A-Z][a-z0-9]+(?:[A-Z][a-z0-9]*){2,}\s*(?:[\)\]]|…|\.\.\.|$)"#

    /// Songs a video's description credits: remix and cover uploads usually say what they
    /// remix ("Original Song: Baazigar O Baazigar", "Singers: Kumar Sanu, Alka Yagnik").
    public static func songsInDescription(_ description: String) -> [SongIdentity] {
        let lines = description.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        func value(_ line: String, _ labels: String) -> String? {
            let pattern = #"^[^\p{L}]*(?:"# + labels + #")\s*(?:name)?\s*[:\-–—]\s*(.+)$"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let r = Range(m.range(at: 1), in: line) else { return nil }
            let v = line[r].trimmingCharacters(in: .whitespaces)
            return v.isEmpty || v.count > 80 ? nil : v
        }
        let songs = lines.compactMap { value($0, "original song|original track|song|track|title|remix of") }
        let artist = lines.compactMap { value($0, "original singers?|singers?|vocals?|artists?|sung by") }.first ?? ""
        var out: [SongIdentity] = []
        for song in songs {
            let title = clean(song.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression))
            guard title.count >= 3 else { continue }
            let identity = SongIdentity(title: title, artist: LRCLIBClient.mainArtist(artist))
            if !out.contains(identity) { out.append(identity) }
            if !artist.isEmpty, !out.contains(SongIdentity(title: title, artist: "")) { out.append(SongIdentity(title: title, artist: "")) }
        }
        return Array(out.prefix(6))
    }

    /// The song a title puts in quotes, and the artist named before it.
    static func quotedSong(_ text: String) -> SongIdentity? {
        let pattern = #"(?:(?:^|\s)(?:'([^']{2,80})'|‘([^’]{2,80})’|"([^"]{2,80})"|“([^”]{2,80})”)(?=$|[\s|,.!?:\-–—(\[])|「([^」]{1,80})」|『([^』]{1,80})』)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        var title: String?
        for i in 1..<m.numberOfRanges {
            if let r = Range(m.range(at: i), in: text) { title = String(text[r]); break }
        }
        guard let whole = Range(m.range, in: text), let raw = title else { return nil }
        let song = clean(raw)
        guard namesASong(song) else { return nil }
        var before = String(text[..<whole.lowerBound])
        before = before.replacingOccurrences(of: #"\([^()]*\)"#, with: " ", options: .regularExpression)
        let artist = clean(before.components(separatedBy: CharacterSet(charactersIn: "|｜•–—:")).last ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -").union(.whitespaces))
        return SongIdentity(title: song, artist: artist.count <= 60 ? artist : "")
    }

    static func clean(_ s: String) -> String {
        var out = " " + s.lowercased() + " "
        for word in noise.sorted(by: { $0.count > $1.count }) {
            out = out.replacingOccurrences(of: " " + word + " ", with: " ")
        }
        // Keep the original capitalisation where possible.
        let kept = s.split(separator: " ").filter { out.contains(" " + $0.lowercased() + " ") }.joined(separator: " ")
        return kept.trimmingCharacters(in: CharacterSet(charactersIn: " -\"'“”‘’()").union(.whitespaces))
    }

    static func isYearOrNoise(_ s: String) -> Bool {
        let lower = s.lowercased()
        if lower.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil { return true }
        return ["bollywood", "hindi", "punjabi", "party", "romantic", "love", "best of", "top", "dj"].contains(where: { lower == $0 || lower.hasPrefix($0 + " ") && lower.count < 22 })
    }
}
