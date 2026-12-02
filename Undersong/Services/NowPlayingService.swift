import AVFoundation
import MediaPlayer
import UndersongCore

/// Direct connection to Apple Music: exact song and position, even with headphones.
/// (Spotify's connection needs their iOS SDK and a client ID; planned next.)
enum NowPlayingService {
    struct Snapshot {
        var identity: SongIdentity
        var position: TimeInterval
        var isPlaying: Bool
    }

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { cont in
            MPMediaLibrary.requestAuthorization { cont.resume(returning: $0 == .authorized) }
        }
    }

    /// Asked only when it's needed: the song plays through headphones, so the mic can't hear
    /// it and Apple Music is the one way to follow it.
    static var shouldAsk: Bool {
        guard MPMediaLibrary.authorizationStatus() == .notDetermined else { return false }
        let headphones: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .usbAudio]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { headphones.contains($0.portType) }
    }

    static func appleMusic() -> Snapshot? {
        guard MPMediaLibrary.authorizationStatus() == .authorized else { return nil }
        let player = MPMusicPlayerController.systemMusicPlayer
        guard let item = player.nowPlayingItem, let title = item.title else { return nil }
        let identity = SongIdentity(title: title,
                                    artist: item.artist ?? "",
                                    album: item.albumTitle,
                                    duration: item.playbackDuration > 0 ? item.playbackDuration : nil,
                                    appleMusicID: item.playbackStoreID.isEmpty ? nil : item.playbackStoreID)
        return Snapshot(identity: identity,
                        position: player.currentPlaybackTime.isFinite ? player.currentPlaybackTime : 0,
                        isPlaying: player.playbackState == .playing)
    }
}
