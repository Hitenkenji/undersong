import SwiftUI

/// While the app sets itself up on launch: the launch screen's mark (from the app icon, in
/// each app's own asset catalog) on its color, in the same place, so the launch screen runs
/// on into it without a change, and the first real screen fades in over it. A spinner only
/// if it takes a while.
struct LaunchMarkScreen: View {
    @State private var slow = false

    var body: some View {
        ZStack {
            Color("LaunchBackground")
            Image("LaunchMark")
                .accessibilityLabel(AppBrand.name)
            ProgressView()
                .tint(Theme.softInk)
                .offset(y: 100)
                .opacity(slow ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .task {
            try? await Task.sleep(for: .seconds(0.8))
            withAnimation(.easeIn(duration: 0.3)) { slow = true }
        }
    }
}
