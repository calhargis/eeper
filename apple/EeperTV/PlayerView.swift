// SPDX-License-Identifier: AGPL-3.0-only

import AVKit
import EeperKit
import SwiftUI

/// Apple's full-screen player, which brings picture-in-picture and the Siri Remote controls.
/// eeper's own actions (switch camera, sign out) sit in the player's menu bar.
struct PlayerView: UIViewControllerRepresentable {
    let playback: PlaybackController
    let cameras: [Camera]
    let selectedCameraID: Int?
    let onSelect: (Int) -> Void
    let onSignOut: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.allowsPictureInPicturePlayback = true
        playback.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        var items: [UIMenuElement] = []
        if cameras.count > 1 {
            let choices = cameras.map { camera in
                UIAction(
                    title: camera.name,
                    state: camera.id == selectedCameraID ? .on : .off
                ) { _ in onSelect(camera.id) }
            }
            items.append(UIMenu(title: "Camera", image: UIImage(systemName: "video"), children: choices))
        }
        items.append(UIAction(title: "Sign out", image: UIImage(systemName: "rectangle.portrait.and.arrow.right")) { _ in
            onSignOut()
        })
        controller.transportBarCustomMenuItems = items
    }
}
