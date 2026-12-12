import EeperKit
import SwiftUI

/// The main screen: the live camera, or why it is not showing.
struct MonitorView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var playback = PlaybackController()

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            content
        }
        .onAppear { updatePlayback(model.streamURL) }
        .onChange(of: model.streamURL) { _, url in updatePlayback(url) }
        .onDisappear { playback.stop() }
    }

    @ViewBuilder private var content: some View {
        if model.cameras.isEmpty, let message = model.message {
            NoticeView(title: "Can't show the camera", detail: message) {
                Button("Try again") { Task { await model.retry() } }
                Button("Sign out", role: .destructive) { model.signOut() }
            }
        } else if model.cameras.isEmpty {
            NoticeView(title: "No cameras", detail: "eeper has no enabled camera. Add one in eeper on your phone or computer.") {
                Button("Try again") { Task { await model.retry() } }
            }
        } else if model.status?.pausedForEmptyCrib == true {
            NoticeView(
                title: "No baby detected in crib",
                detail: "The camera is off while the crib is empty. eeper turns it back on by itself when the thermal sensor sees the baby."
            ) {
                Button(model.busy ? "Starting…" : "Start anyway") { Task { await model.startAnyway() } }
                    .disabled(model.busy)
                Button("Sign out", role: .destructive) { model.signOut() }
            }
        } else {
            PlayerView(
                player: playback.player,
                cameras: model.cameras,
                selectedCameraID: model.selectedCameraID,
                onSelect: { model.select($0) },
                onSignOut: { model.signOut() }
            )
            .ignoresSafeArea()
            StatusBadge(state: playback.state, cameraName: model.selectedCamera?.name ?? "", message: model.message)
                .padding(48)
                .allowsHitTesting(false)
        }
    }

    private func updatePlayback(_ url: URL?) {
        if let url {
            playback.play(url)
        } else {
            playback.stop()
        }
    }
}

/// Top-left label: the camera name and whether the picture is really live.
private struct StatusBadge: View {
    let state: PlaybackController.State
    let cameraName: String
    let message: String?

    var body: some View {
        HStack(spacing: 16) {
            Circle().fill(color).frame(width: 18, height: 18)
            Text(label).font(.headline)
            if !cameraName.isEmpty { Text(cameraName).font(.headline).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.black.opacity(0.55), in: Capsule())
    }

    private var label: String {
        switch state {
        case .live: "LIVE"
        case .connecting: "Connecting…"
        case .reconnecting: message == nil ? "Reconnecting…" : "Can't reach eeper"
        case .idle: "Stopped"
        }
    }

    private var color: Color {
        switch state {
        case .live: .green
        case .connecting, .reconnecting: .orange
        case .idle: .gray
        }
    }
}

/// A full-screen message with actions.
struct NoticeView<Actions: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 32) {
            Text(title).font(.title2).bold()
            Text(detail)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1100)
            HStack(spacing: 40) { actions }
                .padding(.top, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
