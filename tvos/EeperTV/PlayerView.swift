import AVKit
import EeperKit
import SwiftUI

/// Apple's full-screen player, which brings picture-in-picture and the Siri Remote controls.
/// eeper's own actions (switch camera, sign out) sit in the player's menu bar.
struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    let cameras: [Camera]
    let selectedCameraID: Int?
    let onSelect: (Int) -> Void
    let onSignOut: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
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

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        // Coming back from picture-in-picture: the player view never went away, so there is
        // nothing to rebuild.
        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            completionHandler(true)
        }
    }
}
