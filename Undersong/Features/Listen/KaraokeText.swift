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
        line.words.enumerated().reduce(Text("")) { text, item in
            let (i, word) = item
            let lit = i <= wordIndex
            let piece = Text(word.text + (i == line.words.count - 1 ? "" : " "))
                .foregroundStyle(lit ? litColor : baseColor)
            return text + piece
        }
        .font(Theme.lyricFont(script, size: size, weight: .semibold))
        .lineSpacing(Theme.lineSpacing(script, size: size))
        .environment(\.layoutDirection, script.isRightToLeft ? .rightToLeft : .leftToRight)
        .animation(.easeOut(duration: 0.2), value: wordIndex)
    }
}
