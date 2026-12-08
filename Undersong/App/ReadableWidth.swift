import SwiftUI

extension View {
    /// Text at a width that reads well: the full width on an iPhone, a centred column on an
    /// iPad (lines of lyrics or captions across a whole iPad are too long to follow).
    func readableWidth(_ width: CGFloat = 720) -> some View {
        frame(maxWidth: width).frame(maxWidth: .infinity)
    }
}
