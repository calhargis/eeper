// SPDX-License-Identifier: AGPL-3.0-only

import AVFoundation
import EeperKit
import SwiftUI

@main
struct EeperTVApp: App {
    @StateObject private var model = AppModel(
        anchors: bundledAnchors(),
        defaultHost: Bundle.main.object(forInfoDictionaryKey: "EeperDefaultHost") as? String ?? "",
        deviceName: "this Apple TV"
    )
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Playback audio keeps the room sound and picture-in-picture going while another app
        // is in front.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch model.phase {
                case .starting:
                    ProgressView()
                case .setup:
                    SetupView()
                case .main:
                    MonitorView()
                }
            }
            .environmentObject(model)
            .task { await model.resume() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await model.becameActive() }
                }
            }
        }
    }

    /// eeper's local CA, built into the app (apple/README.md says how to add it).
    private static func bundledAnchors() -> [SecCertificate] {
        guard let url = Bundle.main.url(forResource: "eeper-ca", withExtension: "pem"),
              let pem = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return PinnedTrust.certificates(pem: pem)
    }
}
