// SPDX-License-Identifier: AGPL-3.0-only

import AVKit
import SwiftUI

/// Apple's player, which brings picture-in-picture, full screen and the playback controls.
struct PlayerView: UIViewControllerRepresentable {
    let playback: PlaybackController

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.allowsPictureInPicturePlayback = true
        // Going to the Home Screen while the camera plays moves it to picture-in-picture.
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        // PlaybackController writes the lock-screen title itself.
        controller.updatesNowPlayingInfoCenter = false
        playback.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}
