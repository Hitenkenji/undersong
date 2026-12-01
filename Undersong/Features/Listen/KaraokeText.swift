import SwiftUI
import UndersongCore

/// A lyric line whose words light up as they're sung. Text is kept in logical order, so
/// Urdu, Arabic and Farsi lines highlight right to left automatically.
struct KaraokeText: View {
    let line: LyricLine
    let wordIndex: Int
    let script: Script
    var size: CGFloat = 26
    var baseColor: Color = Theme.softInk
    var litColor: Color = Theme.ink

    var body: some View {
        // PDMS Saleem's space is narrow: its words get two.
        let quran = script.isRightToLeft ? Theme.quranFont : nil
        let space = quran?.wordGap ?? " "
        return line.words.enumerated().reduce(Text("")) { text, item in
            let (i, word) = item
            let lit = i <= wordIndex
            let gap = i == line.words.count - 1 ? "" : space
            let piece = (quran?.rosette(word.text, size: size) ?? Text(word.text)) + Text(gap)
            return text + piece.foregroundStyle(lit ? litColor : baseColor)
        }
        .font(Theme.lyricFont(script, size: size, weight: .semibold))
        .lineSpacing(Theme.lineSpacing(script, size: size))
        .environment(\.layoutDirection, script.isRightToLeft ? .rightToLeft : .leftToRight)
        .animation(.easeOut(duration: 0.2), value: wordIndex)
    }
}

extension QuranFont {
    /// PDMS Saleem's end-of-ayah sign holds no number: its "﴿۲﴾" is drawn as the IndoPak
    /// rosette with the number, in KFGQPC Nastaleeq. Nil for any other word or font.
    func rosette(_ word: String, size: CGFloat) -> Text? {
        guard self == .pdmsSaleem, word.hasPrefix("\u{FD3F}"), word.hasSuffix("\u{FD3E}") else { return nil }
        let digits = String(word.unicodeScalars.compactMap { s -> Character? in
            (0x06F0...0x06F9).contains(s.value) ? Character(Unicode.Scalar(s.value - 0x06F0 + 0x0660)!) : nil
        })
        guard !digits.isEmpty else { return nil }
        let rosette = QuranFont.kfgqpcNastaleeq
        return Text(digits).font(.custom(rosette.fontName, size: size * rosette.sizeScale))
    }

    /// Between words: PDMS Saleem's own space is narrow, so it gets two.
    var wordGap: String { self == .pdmsSaleem ? "  " : " " }
}

/// Ayahs in a chosen Quran font, drawn as the card draws them (for settings and previews).
struct QuranAyahText: View {
    let text: String
    let font: QuranFont
    var size: CGFloat = 24

    var body: some View {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let style = Font.custom(font.fontName, size: size * font.sizeScale)
        return words.enumerated().reduce(Text("")) { result, item in
            let gap = item.offset == words.count - 1 ? "" : font.wordGap
            return result + (font.rosette(item.element, size: size) ?? Text(item.element).font(style)) + Text(gap).font(style)
        }
        .lineSpacing(size * font.sizeScale * font.lineGap)
        .environment(\.layoutDirection, .rightToLeft)
    }
}
