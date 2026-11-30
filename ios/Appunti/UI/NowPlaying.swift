import AVFoundation
import MediaPlayer

/// Lock Screen / Control Center info and play-pause controls while a lecture is playing.
enum NowPlaying {
    private static weak var current: AVAudioPlayer?
    private static var configured = false
    /// Play/pause through the app's player, so its UI stays in sync.
    static var toggle: (() -> Void)?

    static func update(title: String?, player: AVAudioPlayer?) {
        let center = MPNowPlayingInfoCenter.default()
        guard let title, let player else {
            center.nowPlayingInfo = nil
            current = nil
            return
        }
        current = player
        configure()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "Appunti",
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? 1.0 : 0.0,
        ]
    }

    private static func configure() {
        guard !configured else { return }
        configured = true
        let c = MPRemoteCommandCenter.shared()
        func handle(_ wantPlaying: Bool?) -> MPRemoteCommandHandlerStatus {
            guard let p = current, let toggle else { return .noActionableNowPlayingItem }
            if wantPlaying == nil || wantPlaying != p.isPlaying { toggle() }
            return .success
        }
        c.playCommand.addTarget { _ in handle(true) }
        c.pauseCommand.addTarget { _ in handle(false) }
        c.togglePlayPauseCommand.addTarget { _ in handle(nil) }
    }
}
