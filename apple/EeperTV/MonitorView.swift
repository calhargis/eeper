// SPDX-License-Identifier: AGPL-3.0-only

import EeperKit
import SwiftUI
import UIKit

/// The main screen: the live camera, or why it is not showing.
struct MonitorView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var playback = PlaybackController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            content
        }
        .onAppear {
            // A monitor must not give way to the screensaver, also while the camera is off.
            UIApplication.shared.isIdleTimerDisabled = true
            updatePlayback(model.streamURL)
        }
        .onChange(of: model.streamURL) { _, url in updatePlayback(url) }
        .onChange(of: scenePhase) { old, phase in
            // Opened again (Home screen, app switcher) while picture-in-picture runs. Only a
            // return from the background counts, so starting picture-in-picture does not end it.
            if old == .background { playback.endPictureInPicture() }
            if phase == .active { playback.resumeLive() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            playback.stop()
        }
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
                Button("Sign out", role: .destructive) { model.signOut() }
            }
        } else if model.status?.pausedForEmptyCrib == true {
            // With an error, the "crib is empty" news is old: say so, and do not claim it.
            // (The button is not disabled while busy: tvOS would move focus to Sign out.)
            NoticeView(
                title: model.message == nil ? "No baby detected in crib" : "Camera status unknown",
                detail: model.message.map { "\($0) When eeper last answered, the crib read empty and the camera was off." }
                    ?? "The camera is off while the crib is empty. eeper turns it back on by itself when the thermal sensor sees the baby."
            ) {
                Button(model.busy ? "Starting…" : "Start anyway") { Task { await model.startAnyway() } }
                Button("Sign out", role: .destructive) { model.signOut() }
            }
        } else {
            PlayerView(
                playback: playback,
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
        case .paused: "Paused"
        case .pictureInPicture: "Picture in Picture"
        case .noPicture: "No picture"
        case .idle: "Stopped"
        }
    }

    private var color: Color {
        switch state {
        case .live: .green
        case .connecting, .reconnecting, .noPicture: .orange
        case .paused, .pictureInPicture, .idle: .gray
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
