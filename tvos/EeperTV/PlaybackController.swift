import AVFoundation
import Foundation
import UIKit

/// Plays one live HLS URL and keeps it playing.
///
/// "LIVE" is shown only while the picture is actually moving: the playback position must
/// have advanced within the last few seconds. A stalled or failed stream shows
/// "Reconnecting" and is reloaded with a growing delay (2 s up to 30 s). The web app's
/// LIVE badge once stayed on over a frozen picture; this is built so that cannot happen.
///
/// A pause by the viewer (Siri Remote or picture-in-picture), or by tvOS when the app goes to
/// the background, shows "Paused" and is left alone. Any other pause (an audio interruption)
/// is handled like a stall. Coming back to the front always returns to the live picture.
@MainActor
final class PlaybackController: ObservableObject {
    enum State: Equatable {
        case idle, connecting, live, reconnecting, paused
    }

    @Published private(set) var state: State = .idle
    let player = AVPlayer()

    /// Not moving for this long: stop saying LIVE.
    private let stallAfter: TimeInterval = 3
    /// Not moving for this long: reload the stream.
    private let reloadAfter: TimeInterval = 8

    private var url: URL?
    private var lastPosition = -1.0
    private var lastProgress = Date.distantPast
    private var loadedAt = Date.distantPast
    private var retryDelay: TimeInterval = 2
    private var retryTask: Task<Void, Never>?
    private var watchdog: Timer?
    /// A pause to leave alone: the viewer's, or tvOS's for the background. Reloading in the
    /// background would only be paused again.
    private var deliberatePause = false
    private var rateObserver: NSObjectProtocol?

    init() {
        rateObserver = NotificationCenter.default.addObserver(
            forName: AVPlayer.rateDidChangeNotification,
            object: player,
            queue: .main
        ) { [weak self] note in
            let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
            Task { @MainActor in self?.rateChanged(reason) }
        }
    }

    deinit {
        if let rateObserver { NotificationCenter.default.removeObserver(rateObserver) }
    }

    func play(_ url: URL) {
        if self.url == url, state != .idle { return }
        self.url = url
        retryTask?.cancel()
        retryTask = nil
        retryDelay = 2
        state = .connecting
        load()
        startWatchdog()
    }

    /// Back in front: show the live picture. tvOS pauses video in the background (without
    /// picture-in-picture), and a monitor should not wait for a press of Play. This looks at
    /// the player, not at `state`, because the app can be suspended before the watchdog sees
    /// the pause. A picture that is still playing (picture-in-picture) is left alone.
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
        state = .idle
    }

    private func load() {
        guard let url else { return }
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        deliberatePause = false
        player.play()
        loadedAt = Date()
        lastPosition = -1
    }

    /// A pause asked for through the player (the viewer's Play/Pause) or made for the
    /// background is deliberate. The reason is read with the current rate, so a late notice
    /// cannot leave a stale pause behind after the player plays again.
    private func rateChanged(_ reason: AVPlayer.RateDidChangeReason?) {
        // A background pause that lands when the app is already back in front is a stall.
        let forBackground = reason == .appBackgrounded && UIApplication.shared.applicationState != .active
        deliberatePause = player.rate == 0 && player.currentItem != nil
            && (reason == .setRateCalled || forBackground)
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
            return
        }
        let position = item.currentTime().seconds
        if position.isFinite, position > lastPosition + 0.05 {
            let firstSample = lastPosition < 0
            lastPosition = position
            if !firstSample { // it moved since the previous check
                lastProgress = now
                if state != .live {
                    state = .live
                    retryDelay = 2
                }
            }
            return
        }
        // Not moving.
        let stuckFor = now.timeIntervalSince(max(lastProgress, loadedAt))
        if state == .live || state == .paused, stuckFor > stallAfter {
            state = .reconnecting
        }
        if stuckFor > reloadAfter {
            // Also from .connecting: a stream that never starts must not say "Connecting" forever.
            state = .reconnecting
            scheduleReload()
        }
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
