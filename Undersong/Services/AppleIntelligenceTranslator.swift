import Foundation
import UndersongCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Song-aware translation with Apple Intelligence's on-device model: free, private and
/// offline. Only on devices that support Apple Intelligence (iPhone 15 Pro and newer, with
/// it turned on). Returns nil whenever it can't help, so the caller falls back.
enum AppleIntelligenceTranslator {
    static func translate(_ request: TranslationRequest) async -> [TranslatedLine]? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return await Implementation.translate(request)
        }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
private enum Implementation {
    @Generable
    struct Line {
        @Guide(description: "The line number from the input")
        var index: Int
        @Guide(description: "What the line means, in natural, singable English that keeps the feeling")
        var meaning: String
    }

    @Generable
    struct Verse {
        var lines: [Line]
    }

    static func translate(_ request: TranslationRequest) async -> [TranslatedLine]? {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            print("[Undersong] Apple Intelligence unavailable: \(model.availability)")
            return nil
        }
        let from = request.source.map { languageName($0) } ?? "the original language"
        let to = languageName(request.target)
        let instructions = """
        You translate song lyrics from \(from) into \(to) for a listener who wants to understand \
        what they are singing. Translate the meaning, not word by word. Keep the emotion and \
        imagery. Hindi and Urdu songs use poetic words: dil is heart, jaan is beloved or life, \
        ishq and mohabbat are love, sanam and dilbar are beloved, khuda and rabb are God, \
        yaar is friend or lover, judaai is separation, tanhaai is loneliness, wafa is loyalty \
        in love, nazar is gaze. Return one translation for every input line, with the same index.
        """
        // The on-device model has a small context, so translate a verse or two at a time.
        var out: [TranslatedLine] = []
        let chunks = stride(from: 0, to: request.lines.count, by: 8).map { Array($0..<min($0 + 8, request.lines.count)) }
        for chunk in chunks {
            let session = LanguageModelSession(instructions: instructions)
            let prompt = "Song: \(request.song.title) by \(request.song.artist)\n" +
                chunk.map { "\($0). \(request.lines[$0])" }.joined(separator: "\n")
            do {
                let response = try await session.respond(to: prompt, generating: Verse.self)
                let wanted = Set(chunk)
                for line in response.content.lines where wanted.contains(line.index) && !line.meaning.isEmpty {
                    out.append(TranslatedLine(index: line.index, meaning: line.meaning))
                }
            } catch {
                print("[Undersong] Apple Intelligence translation failed: \(error)")
                return out.isEmpty ? nil : out
            }
        }
        return out
    }

    static func languageName(_ language: SongLanguage) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue) ?? language.rawValue
    }
}
#endif
