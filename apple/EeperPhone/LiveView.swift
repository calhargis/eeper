// SPDX-License-Identifier: AGPL-3.0-only

import EeperKit
import EeperUI
import SwiftUI

/// The main screen: the live camera with its sound, or why it is not showing.
struct LiveView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var playback = PlaybackController()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsSettings = false

    /// A locked phone cannot say that the sound has ended: with no sound to play, iOS puts
    /// the app to sleep. So the screen says it while the parent still looks at it.
    private let lockedNote = "With the screen locked, the sound stops when eeper turns the camera off or the connection is lost, and may not come back by itself. Open eeper to listen again."

    var body: some View {
        VStack(spacing: 12) {
            header.padding(.horizontal, 16)
            content
            if showsPlayer {
                VStack(spacing: 4) {
                    Text(SafetyCopy.sound)
                    Text(lockedNote)
                }
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            }
            SafetyFooter().padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
        .onAppear(perform: updatePlayback)
        .onChange(of: model.streamURL) { _, _ in updatePlayback() }
        // The camera name is the lock-screen title.
        .onChange(of: model.selectedCamera?.name) { _, _ in updatePlayback() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { playback.resumeLive() }
        }
        .onDisappear {
            // Only when the screen is really gone (sign-out). The player's own full screen
            // must not stop the stream if it makes this view disappear for a moment.
            if model.phase != .main { playback.stop() }
        }
        .sheet(isPresented: $showsSettings) { SettingsView() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if showsPlayer { badge }
            Spacer()
            if model.cameras.count > 1 {
                Menu {
                    Picker("Camera", selection: Binding(
                        get: { model.selectedCameraID ?? -1 },
                        set: { model.select($0) }
                    )) {
                        ForEach(model.cameras) { camera in
                            Text(camera.name).tag(camera.id)
                        }
                    }
                } label: {
                    Label("Camera", systemImage: "video")
                }
            }
            Button { showsSettings = true } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .frame(minHeight: 44)
    }

    private var showsPlayer: Bool {
        !model.cameras.isEmpty && model.status?.pausedForEmptyCrib != true
    }

    @ViewBuilder private var content: some View {
        if model.cameras.isEmpty, let message = model.message {
            NoticeView(title: "Can't show the camera", detail: message) {
                tryAgain
            }
        } else if model.cameras.isEmpty {
            NoticeView(title: "No cameras", detail: "eeper has no enabled camera. Add one in eeper in your browser.") {
                tryAgain
            }
        } else if model.status?.pausedForEmptyCrib == true {
            // With an error, the "crib is empty" news is old: say so, and do not claim it.
            // Without one, the words are the web app's (web/src/routes/live/+page.svelte).
            NoticeView(
                title: model.message == nil ? "No baby detected in crib" : "Camera status unknown",
                detail: model.message.map { "\($0) When eeper last answered, the crib read empty and the camera was off." }
                    ?? "The camera is off to save power. It starts again on its own as soon as the thermal sensor sees someone."
            ) {
                Button(model.busy ? "Starting…" : "Start anyway") { Task { await model.startAnyway() } }
                    .buttonStyle(.bordered)
                    .disabled(model.busy)
            }
        } else {
            PlayerView(playback: playback)
                .background(.black)
        }
    }

    private var tryAgain: some View {
        Button(model.busy ? "Trying…" : "Try again") { Task { await model.retry() } }
            .buttonStyle(.bordered)
            .disabled(model.busy)
    }

    /// The camera name and whether the picture is really live.
    private var badge: some View {
        let name = model.selectedCamera?.name ?? ""
        return switch playback.state {
        case .live: StatusBadge("LIVE", tone: .ok, detail: name)
        case .pictureInPicture: StatusBadge("Picture in Picture", tone: .ok, detail: name)
        case .connecting: StatusBadge("Connecting…", tone: .warn, detail: name)
        case .reconnecting:
            StatusBadge(model.message == nil ? "Reconnecting…" : "Can't reach eeper", tone: .warn, detail: name)
        case .noPicture: StatusBadge("No picture", tone: .warn, detail: name)
        case .paused: StatusBadge("Paused", tone: .idle, detail: name)
        case .idle: StatusBadge("Stopped", tone: .idle, detail: name)
        }
    }

    private func updatePlayback() {
        if let url = model.streamURL {
            let name = model.selectedCamera?.name ?? ""
            playback.play(url, title: name.isEmpty ? "eeper" : "eeper – \(name)")
        } else {
            playback.stop()
        }
    }
}
