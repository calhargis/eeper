import AVFoundation
import Foundation

/// Plays one live HLS URL and keeps it playing.
///
/// "LIVE" is shown only while the picture is actually moving: the playback position must
/// have advanced within the last few seconds. A stalled or failed stream shows
/// "Reconnecting" and is reloaded with a growing delay (2 s up to 30 s). The web app's
/// LIVE badge once stayed on over a frozen picture; this is built so that cannot happen.
/// A pause by the viewer (Siri Remote or picture-in-picture) shows "Paused" and is left alone.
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

    /// Back in front: tvOS pauses video in the background (without picture-in-picture), and a
    /// monitor should show the live picture again, not wait for a press of Play.
    func resumeLive() {
        guard url != nil, state == .paused else { return }
        retryTask?.cancel()
        retryTask = nil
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
        player.play()
        loadedAt = Date()
        lastPosition = -1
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
        // Paused by the viewer (a failed item also pauses, but that was handled above).
        if player.timeControlStatus == .paused {
            if state == .live || state == .reconnecting { state = .paused }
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
