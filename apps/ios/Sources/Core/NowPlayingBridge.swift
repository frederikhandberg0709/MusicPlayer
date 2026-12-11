import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/// Bridges iOS `AVAudioSession`, Lock Screen `MPNowPlayingInfoCenter`, and `MPRemoteCommandCenter`
/// to `MusicPlayerController`'s `MediaControlEvent` pipeline.
final class NowPlayingBridge {
    private let onEvent: (MediaControlEvent) -> Void
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var notificationObservers: [NSObjectProtocol] = []

    private var lastTrackKey: String = ""
    private var lastArtworkPath: String?
    private var cachedArtwork: MPMediaItemArtwork?
    private var lastState: PlaybackState = .stopped
    private var lastSyncDate: Date?
    private var lastSyncedPosition: Double = 0
    private var lastSyncedRate: Double = 1.0

    init(onEvent: @escaping (MediaControlEvent) -> Void) {
        self.onEvent = onEvent
        configureAudioSession(activate: true)
        installAudioSessionObservers()
        installRemoteCommands()
        DispatchQueue.main.async {
            UIApplication.shared.beginReceivingRemoteControlEvents()
        }
    }

    deinit {
        for (cmd, token) in commandTargets {
            cmd.removeTarget(token)
        }
        for obs in notificationObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func sync(state: AppState, forcePositionSync: Bool = false) {
        if state.playing {
            configureAudioSession(activate: true)
        }

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = state.hasTrack
        center.pauseCommand.isEnabled = state.hasTrack
        center.togglePlayPauseCommand.isEnabled = state.hasTrack
        center.stopCommand.isEnabled = state.hasTrack
        center.nextTrackCommand.isEnabled = state.canGoNext
        center.previousTrackCommand.isEnabled = state.canGoPrevious || state.hasTrack
        let canSeek = state.hasTrack && state.durationSecs > 0
        center.changePlaybackPositionCommand.isEnabled = canSeek
        center.skipForwardCommand.isEnabled = canSeek
        center.skipBackwardCommand.isEnabled = canSeek

        guard state.hasTrack else {
            if !lastTrackKey.isEmpty {
                lastTrackKey = ""
                lastArtworkPath = nil
                cachedArtwork = nil
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            }
            return
        }

        let trackKey = "\(state.currentTrackId)|\(state.currentTitle)|\(state.currentArtist)|\(state.currentAlbum)|\(state.currentArtworkPath ?? "")|\(Int(state.durationSecs))"
        let metadataChanged = trackKey != lastTrackKey

        let now = Date()
        let rateChanged = abs(lastSyncedRate - state.playbackSpeed) > 0.01
        let stateChanged = lastState != state.playbackState
        let positionDrifted: Bool = {
            guard let prevDate = lastSyncDate else { return true }
            if state.playbackState == .playing {
                let expected = lastSyncedPosition + now.timeIntervalSince(prevDate) * lastSyncedRate
                return abs(state.positionSecs - expected) > 1.25
            }
            return abs(state.positionSecs - lastSyncedPosition) > 1.25
        }()

        guard metadataChanged || stateChanged || rateChanged || positionDrifted || forcePositionSync else {
            return
        }

        if state.currentArtworkPath != lastArtworkPath {
            lastArtworkPath = state.currentArtworkPath
            cachedArtwork = Self.loadArtwork(path: state.currentArtworkPath)
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: state.currentTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, state.positionSecs),
            MPNowPlayingInfoPropertyPlaybackRate: state.playing ? state.playbackSpeed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: state.playbackSpeed,
        ]
        if !state.currentArtist.isEmpty {
            info[MPMediaItemPropertyArtist] = state.currentArtist
        }
        if !state.currentAlbum.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = state.currentAlbum
        }
        if state.durationSecs > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = state.durationSecs
        }
        if let artwork = cachedArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        lastTrackKey = trackKey
        lastState = state.playbackState
        lastSyncedPosition = state.positionSecs
        lastSyncedRate = state.playbackSpeed
        lastSyncDate = now
    }

    private func configureAudioSession(activate: Bool) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        if activate {
            try? session.setActive(true)
        }
    }

    private func installAudioSessionObservers() {
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        let interruption = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType)
            else { return }

            switch type {
            case .began:
                self.onEvent(.pause)
            case .ended:
                let rawOpts = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                let opts = AVAudioSession.InterruptionOptions(rawValue: rawOpts)
                if opts.contains(.shouldResume) {
                    self.configureAudioSession(activate: true)
                    self.onEvent(.play)
                }
            @unknown default:
                break
            }
        }
        notificationObservers.append(interruption)

        let routeChange = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
            else { return }
            if reason == .oldDeviceUnavailable {
                self.onEvent(.pause)
            }
        }
        notificationObservers.append(routeChange)
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        func bind(_ cmd: MPRemoteCommand, _ handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            let token = cmd.addTarget(handler: handler)
            commandTargets.append((cmd, token))
        }

        bind(center.playCommand) { [weak self] _ in
            self?.onEvent(.play)
            return .success
        }
        bind(center.pauseCommand) { [weak self] _ in
            self?.onEvent(.pause)
            return .success
        }
        bind(center.togglePlayPauseCommand) { [weak self] _ in
            self?.onEvent(.togglePlayPause)
            return .success
        }
        bind(center.stopCommand) { [weak self] _ in
            self?.onEvent(.stop)
            return .success
        }
        bind(center.nextTrackCommand) { [weak self] _ in
            self?.onEvent(.next)
            return .success
        }
        bind(center.previousTrackCommand) { [weak self] _ in
            self?.onEvent(.previous)
            return .success
        }
        bind(center.changePlaybackPositionCommand) { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            self?.onEvent(.setPosition(positionSecs: posEvent.positionTime))
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [15]
        bind(center.skipForwardCommand) { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            self?.onEvent(.seekRelative(deltaSecs: interval))
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        bind(center.skipBackwardCommand) { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            self?.onEvent(.seekRelative(deltaSecs: -interval))
            return .success
        }
    }

    private static func loadArtwork(path: String?) -> MPMediaItemArtwork? {
        guard let path, !path.isEmpty, let image = UIImage(contentsOfFile: path) else {
            return nil
        }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
