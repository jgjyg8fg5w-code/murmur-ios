import MediaPlayer

/// Presses on the AirPods. iOS hands them out as music commands: once is play or pause, twice is next, three times is previous.
/// It only does so for the app that owns the sound, see `solo` in Sound. Press and hold always belongs to iOS.
final class Buttons {
    var onPress: ((Int) -> Void)?
    private var targets: [(MPRemoteCommand, Any)] = []

    func start() {
        guard targets.isEmpty else { return }
        let c = MPRemoteCommandCenter.shared()
        let presses: [(MPRemoteCommand, Int)] = [(c.togglePlayPauseCommand, 1), (c.playCommand, 1), (c.pauseCommand, 1),
                                                 (c.nextTrackCommand, 2), (c.previousTrackCommand, 3)]
        for (command, count) in presses {
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                self?.onPress?(count)
                return .success
            }
            targets.append((command, target))
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "Murmur", MPMediaItemPropertyArtist: "Listening",
                                                           MPNowPlayingInfoPropertyPlaybackRate: 1.0]
    }

    func stop() {
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
