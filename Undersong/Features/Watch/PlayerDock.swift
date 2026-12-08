import SwiftUI
import UIKit
import UndersongCore

/// The app's one YouTube player, kept on screen whichever tab is showing, so leaving the
/// Watch tab doesn't stop the video: a web view taken off screen is paused by iOS, and
/// YouTube's rules ask for a player that's seen, not one heard from nowhere. On the Watch
/// tab it fills the space the tab keeps for it (`PlayerSlot`); on any other it's a small
/// player above the tab bar (YouTube's smallest, 200 points tall), with play, back to
/// Watch, and close beside it, never over it.
@MainActor
@Observable
final class PlayerDock {
    let player = YouTubePlayer()
    /// The video playing, if any.
    var video: EmbeddedVideo?
    /// Where the Watch tab keeps room for the player (in the window), while it's showing.
    var slot: CGRect?
    /// The `PlayerSlot` that set `slot`: one going away clears only its own (when a new one
    /// appears first, as on turning an iPad, the video stays in the new one).
    var slotOwner: UUID?
    /// Where the tab bar starts (in the window), for the small player above it.
    var barTop: CGFloat?

    /// Playing, but not on the Watch tab: the small player shows.
    var isMini: Bool { video != nil && slot == nil }

    /// YouTube's smallest player is 200 by 200.
    static let miniHeight: CGFloat = 200
    static let barHeight: CGFloat = 52
    /// The room the small player takes above the tab bar.
    static let miniRoom: CGFloat = miniHeight + barHeight + 14
}

/// The space on the Watch tab where the video shows (16:9, the full width).
struct PlayerSlot: View {
    @Environment(PlayerDock.self) private var dock
    @State private var id = UUID()

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .global)
                    Color.clear
                        .onAppear { claim(frame) }
                        .onChange(of: frame) { _, new in claim(new) }
                }
            }
            .onDisappear {
                guard dock.slotOwner == id else { return }
                dock.slotOwner = nil
                dock.slot = nil
            }
    }

    private func claim(_ frame: CGRect) {
        dock.slotOwner = id
        dock.slot = frame
    }
}

/// The Watch tab: the video, then what's said in it, one above the other; side by side on a
/// wide screen held sideways (an iPad in landscape), where a video the full width would
/// fill the screen and leave the words no room.
struct WatchLayout<Video: View, Words: View>: View {
    private let video: Video
    private let words: Words

    init(@ViewBuilder video: () -> Video, @ViewBuilder words: () -> Words) {
        self.video = video()
        self.words = words()
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 900 && proxy.size.width > proxy.size.height * 1.1
            // One layout that changes direction, not two: the video's view stays the same one
            // when an iPad turns, so the player moves with it instead of dropping to the small one.
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                VStack(spacing: 0) {
                    video
                    if wide { Spacer(minLength: 0) }
                }
                .frame(width: wide ? proxy.size.width * 0.55 : proxy.size.width)
                .frame(maxHeight: wide ? .infinity : nil, alignment: .top)
                // Above the words: the video gets its full size first, the words what's left.
                .layoutPriority(wide ? 0 : 1)
                VStack(spacing: 0) { words }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // Beside the video the words start at the top of the screen: scrolled, they'd
                    // run up under the tabs and the buttons there.
                    .clipShape(wide ? AnyShape(Rectangle()) : AnyShape(Rectangle().inset(by: -2000)))
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
    }
}

extension View {
    /// The tabs' root: hosts the player over every tab (see `PlayerDock`).
    func hostsPlayer(_ dock: PlayerDock, open: @escaping () -> Void, close: @escaping () -> Void) -> some View {
        modifier(PlayerDockHost(dock: dock, open: open, close: close))
    }

    /// Each tab's content: notes where the tab bar starts, and keeps clear of the small
    /// player so nothing is hidden under it.
    func roomForPlayer(_ dock: PlayerDock) -> some View {
        modifier(PlayerRoom(dock: dock))
    }
}

private struct PlayerRoom: ViewModifier {
    let dock: PlayerDock

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if dock.isMini { Color.clear.frame(height: PlayerDock.miniRoom) }
            }
            .background {
                GeometryReader { proxy in
                    let bottom = proxy.frame(in: .global).maxY
                    Color.clear
                        .onAppear { dock.barTop = bottom }
                        .onChange(of: bottom) { _, new in dock.barTop = new }
                }
            }
    }
}

private struct PlayerDockHost: ViewModifier {
    let dock: PlayerDock
    let open: () -> Void
    let close: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// An iPad at full width keeps its tabs at the top: the small player goes at the bottom.
    private var tabsOnTop: Bool { UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular }

    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { proxy in
                if let video = dock.video {
                    let mini = dock.slot == nil
                    let rect = playerRect(in: proxy)
                    ZStack(alignment: .topLeading) {
                        if mini {
                            // A backdrop down to the tab bar, so the tab's content doesn't peek
                            // out between them ("Fl…" of Float did).
                            LinearGradient(stops: [.init(color: Theme.midnight.opacity(0), location: 0),
                                                   .init(color: Theme.midnight.opacity(0.96), location: 0.12)],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(width: proxy.size.width, height: rect.height + PlayerDock.barHeight + 34)
                                .position(x: proxy.size.width / 2, y: rect.maxY + 10 - (rect.height + PlayerDock.barHeight + 34) / 2)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                            // The card behind the small player and its bar.
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Theme.midnight)
                                .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
                                .frame(width: rect.width, height: rect.height + PlayerDock.barHeight)
                                .position(x: rect.midX, y: rect.midY - PlayerDock.barHeight / 2)
                                .transition(.opacity)
                        }
                        // Always this one view, so the video plays on as it moves.
                        YouTubePlayerView(player: dock.player, videoID: video.id)
                            .frame(width: rect.width, height: rect.height)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: mini ? 16 : 0,
                                                              bottomTrailingRadius: mini ? 16 : 0, topTrailingRadius: 0, style: .continuous))
                            .position(x: rect.midX, y: rect.midY)
                        if mini {
                            MiniPlayerBar(player: dock.player, video: video, open: open, close: close)
                                .frame(width: rect.width, height: PlayerDock.barHeight)
                                .position(x: rect.midX, y: rect.minY - PlayerDock.barHeight / 2)
                                .transition(.opacity)
                        }
                    }
                    .animation(.snappy(duration: 0.3), value: mini)
                }
            }
            .ignoresSafeArea()
        }
    }

    /// The Watch tab's space for it, or the small player's place above the tab bar.
    private func playerRect(in proxy: GeometryProxy) -> CGRect {
        let origin = proxy.frame(in: .global).origin
        if let slot = dock.slot { return slot.offsetBy(dx: -origin.x, dy: -origin.y) }
        let width = min(proxy.size.width - 24, PlayerDock.miniHeight * 16 / 9)
        if tabsOnTop {
            let bottom = proxy.size.height - max(proxy.safeAreaInsets.bottom, 20)
            return CGRect(x: (proxy.size.width - width) / 2, y: bottom - 10 - PlayerDock.miniHeight, width: width, height: PlayerDock.miniHeight)
        }
        // Above the tab bar, wherever it starts; if that isn't known yet, where it usually is.
        let usual = proxy.size.height - max(proxy.safeAreaInsets.bottom, 34) - 62
        let measured = dock.barTop.map { $0 - origin.y }
        let bar = measured.map { $0 > proxy.size.height * 0.6 && $0 <= proxy.size.height - proxy.safeAreaInsets.bottom - 40 ? $0 : usual } ?? usual
        return CGRect(x: (proxy.size.width - width) / 2, y: bar - 10 - PlayerDock.miniHeight, width: width, height: PlayerDock.miniHeight)
    }
}

/// Play or pause, the video's name, back to Watch, and close: above the small player.
private struct MiniPlayerBar: View {
    let player: YouTubePlayer
    let video: EmbeddedVideo
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            PlayPauseButton(player: player, size: 36)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(video.title).font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    Text("\(video.channel) on YouTube").font(.caption2).foregroundStyle(Theme.softInk).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to the video")
            Button(action: open) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.subheadline.weight(.semibold)).frame(width: 36, height: 36)
            }
            .accessibilityLabel("Back to the video")
            Button(action: close) {
                Image(systemName: "xmark").font(.subheadline.weight(.semibold)).frame(width: 36, height: 36)
            }
            .accessibilityLabel("Stop the video")
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 10)
    }
}

/// The app's own play and pause, beside YouTube's player rather than on it: one tap,
/// a big target, whatever YouTube's player is showing.
struct PlayPauseButton: View {
    let player: YouTubePlayer
    var size: CGFloat = 48

    var body: some View {
        Button { player.togglePlay() } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : player.state == .ended ? "arrow.counterclockwise" : "play.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: size, height: size)
                .background(Theme.saffron, in: Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
    }
}

/// Under the video on the Watch tab: play or pause, and whose video it is.
struct PlayerControlsRow: View {
    let player: YouTubePlayer
    let video: EmbeddedVideo

    var body: some View {
        HStack(spacing: 12) {
            PlayPauseButton(player: player)
            VStack(alignment: .leading, spacing: 2) {
                Text(video.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text("Video by \(video.channel) on YouTube").font(.caption).foregroundStyle(Theme.softInk).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
