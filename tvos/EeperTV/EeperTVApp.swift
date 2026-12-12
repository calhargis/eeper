import AVFoundation
import SwiftUI

@main
struct EeperTVApp: App {
    @StateObject private var model = AppModel()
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
                if phase == .active, model.phase == .main {
                    Task { await model.refreshStatus() }
                }
            }
        }
    }
}
