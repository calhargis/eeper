// SPDX-License-Identifier: AGPL-3.0-only

import AVKit
import MediaPlayer
import UIKit

/// Plays one live HLS URL and keeps it playing. The rules are the Apple TV app's
/// (apple/EeperTV/PlaybackController.swift). This is the iPhone's own copy, because the
/// background means something else on a phone.
///
/// "LIVE" is shown only while the picture is really showing: the playback position moved
/// within the last few seconds, and the player view has a picture. The sound alone also
/// moves the position, so sound with no picture for a while says "No picture". A stalled or
/// failed stream shows "Reconnecting" and is reloaded with a growing delay (2 s up to 30 s).
///
/// A pause by the viewer (the player's controls, the lock screen, picture-in-picture) shows
/// "Paused" and is left alone. So is the pause iOS makes when a call or another app's sound
/// takes the audio: playing again would take the audio back from that app. The stream
/// returns when iOS says the audio is free. Any other pause is handled like a stall.
/// Coming back to the front always returns to the live picture.
///
/// With the screen locked or another app in front, the sound keeps playing and no picture
/// is expected. In picture-in-picture the picture is in the small window, not in the player
/// view. Neither is a fault, and neither reloads the stream.
@MainActor
final class PlaybackController: NSObject, ObservableObject {
    enum State: Equatable {
        case idle, connecting, live, reconnecting, paused, pictureInPicture, noPicture
    }

    @Published private(set) var state: State = .idle
    let player = AVPlayer()

    /// Not moving for this long: stop saying LIVE.
    private let stallAfter: TimeInterval = 3
    /// Not moving for this long: reload the stream.
    private let reloadAfter: TimeInterval = 8
    /// Moving in front with no picture for this long: say "No picture".
    private let noPictureAfter: TimeInterval = 8

    private var url: URL?
    private var lastPosition = -1.0
    private var lastProgress = Date.distantPast
    private var loadedAt = Date.distantPast
    private var noPictureSince: Date?
    private var retryDelay: TimeInterval = 2
    private var retryTask: Task<Void, Never>?
    private var watchdog: Timer?
    /// A pause to leave alone: the viewer's, or one iOS made for the background or for
    /// another sound.
    private var deliberatePause = false
    /// The pause is iOS's, for a call or another app's sound.
    private var interrupted = false
    private var rateObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var remoteCommands: [(command: MPRemoteCommand, target: Any)] = []
    /// The player view on the screen now.
    private weak var display: AVPlayerViewController?
    private weak var pictureInPicture: AVPlayerViewController?

    override init() {
        super.init()
        // The stream URL is on this device's own loopback: another device cannot play it.
        player.allowsExternalPlayback = false
        // Keep the sound when the screen locks. By default iOS pauses a player that shows
        // video when its app leaves the front.
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        rateObserver = NotificationCenter.default.addObserver(
            forName: AVPlayer.rateDidChangeNotification,
            object: player,
            queue: .main
        ) { [weak self] note in
            let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
            Task { @MainActor in self?.rateChanged(reason) }
        }
        // AVPlayer pauses by itself when a call or another app's sound takes the audio.
        // iOS says when that has ended, and whether this app may play again unasked.
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                == AVAudioSession.InterruptionType.ended.rawValue,
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            else { return }
            Task { @MainActor in self?.interruptionEnded() }
        }
        // Play and Pause on the lock screen, in Control Center and on headphones.
        let commands = MPRemoteCommandCenter.shared()
        handle(commands.playCommand) { $0.resumeLive() }
        handle(commands.pauseCommand) { $0.player.pause() }
        handle(commands.togglePlayPauseCommand) { $0.player.rate == 0 ? $0.resumeLive() : $0.player.pause() }
    }

    deinit {
        if let rateObserver { NotificationCenter.default.removeObserver(rateObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        for (command, target) in remoteCommands { command.removeTarget(target) }
    }

    /// Shows the picture in this player view.
    func attach(_ controller: AVPlayerViewController) {
        controller.player = player
        controller.delegate = self
        display = controller
    }

    /// - Parameter title: what the lock screen shows, for example "eeper – Nursery".
    func play(_ url: URL, title: String) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyIsLiveStream: true,
        ]
        if self.url == url, state != .idle { return }
        self.url = url
        retryTask?.cancel()
        retryTask = nil
        retryDelay = 2
        state = .connecting
        load()
        startWatchdog()
    }

    /// Back in front, or Play on the lock screen: go to the live picture. A paused live
    /// stream is old, so this loads it again. It looks at the player, not at `state`,
    /// because the app can be suspended before the watchdog sees a pause. A stream that is
    /// still playing (the sound in the background, picture-in-picture) is left alone.
    func resumeLive() {
        guard url != nil, player.timeControlStatus == .paused else { return }
        retryTask?.cancel()
        retryTask = nil
        retryDelay = 2
        state = .connecting
        load()
    }

    func stop() {
        url = nil
        watchdog?.invalidate()
        watchdog = nil
        retryTask?.cancel()
        retryTask = nil
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        state = .idle
    }

    private func load() {
        guard let url else { return }
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        deliberatePause = false
        interrupted = false
        player.play()
        loadedAt = Date()
        lastPosition = -1
        noPictureSince = nil
    }

    private func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlaybackController) -> Void) {
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor in
                if let self { action(self) }
            }
            return .success
        }
        remoteCommands.append((command, target))
    }

    /// A pause asked for through the player (the viewer's Pause), made for the background,
    /// or made because something else took the audio is deliberate. The reason is read with
    /// the current rate, so a late notice cannot leave a stale pause behind after the player
    /// plays again.
    private func rateChanged(_ reason: AVPlayer.RateDidChangeReason?) {
        let paused = player.rate == 0 && player.currentItem != nil
        // A background pause that lands when the app is already back in front is a stall.
        let forBackground = reason == .appBackgrounded && UIApplication.shared.applicationState != .active
        interrupted = paused && reason == .audioSessionInterrupted
        deliberatePause = paused && (reason == .setRateCalled || forBackground || interrupted)
    }

    /// The call or the other sound is over. Only a pause it made is ended: the viewer's
    /// own pause stays.
    private func interruptionEnded() {
        if interrupted { resumeLive() }
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
    }

    private func check() {
        guard url != nil, retryTask == nil, let item = player.currentItem else { return }
        let now = Date()
        if item.status == .failed {
            state = .reconnecting
            scheduleReload()
            return
        }
        if deliberatePause {
            state = .paused
            lastProgress = now
            noPictureSince = nil
            return
        }
        let position = item.currentTime().seconds
        if position.isFinite, position > lastPosition + 0.05 {
            let firstSample = lastPosition < 0
            lastPosition = position
            if !firstSample { // it moved since the previous check
                lastProgress = now
                let moving = movingState(now)
                if state != moving {
                    state = moving
                    retryDelay = 2
                }
            }
            return
        }
        // Not moving. (A short stall keeps the no-picture count; a reload starts it again.)
        let stuckFor = now.timeIntervalSince(max(lastProgress, loadedAt))
        if state != .connecting, state != .reconnecting, stuckFor > stallAfter {
            state = .reconnecting
        }
        if stuckFor > reloadAfter {
            // Also from .connecting: a stream that never starts must not say "Connecting" forever.
            state = .reconnecting
            scheduleReload()
        }
    }

    /// What a moving position means. In picture-in-picture the picture moves in the small
    /// window. In the background nobody sees the badge and no picture is expected. In front,
    /// the sound alone is not LIVE: the player view must show a picture, and after
    /// `noPictureAfter` without one the badge says so.
    private func movingState(_ now: Date) -> State {
        if pictureInPicture != nil {
            noPictureSince = nil
            return .pictureInPicture
        }
        if UIApplication.shared.applicationState == .background || display?.isReadyForDisplay == true {
            noPictureSince = nil
            return .live
        }
        let since = noPictureSince ?? now
        noPictureSince = since
        return now.timeIntervalSince(since) > noPictureAfter ? .noPicture : .connecting
    }

    private func scheduleReload() {
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        player.replaceCurrentItem(with: nil)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.retryTask = nil
            self?.load()
        }
    }
}

// MARK: picture-in-picture

extension PlaybackController: @preconcurrency AVPlayerViewControllerDelegate {
    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        pictureInPicture = playerViewController
    }

    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        pictureInPicture = nil
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        pictureInPicture = nil
        // Closing the small window pauses the player. In front, show the live picture; in
        // the background the pause (the viewer's Close) is left alone.
        if UIApplication.shared.applicationState == .active { resumeLive() }
    }

    // The player view never went away, so there is nothing to rebuild.
    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}
