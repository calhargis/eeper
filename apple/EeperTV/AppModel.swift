// SPDX-License-Identifier: AGPL-3.0-only

import EeperKit
import Foundation
import Security
import SwiftUI

/// The app's state: who we are signed in as, which camera to show, and whether eeper is
/// streaming it right now.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case starting, setup, main
    }

    @Published private(set) var phase: Phase = .starting
    @Published private(set) var cameras: [Camera] = []
    @Published private(set) var selectedCameraID: Int?
    @Published private(set) var status: StreamingStatus?
    @Published private(set) var message: String?
    @Published private(set) var busy = false

    private var client: EeperClient?
    /// Published because `streamURL` depends on it: a restarted relay has a new port.
    @Published private var proxy: HLSProxy?
    /// Polls eeper while signed in, or retries a saved sign-in that could not reach eeper.
    private var pollTask: Task<Void, Never>?
    /// Changes on every sign-in attempt and on sign-out. Work that finds a different value
    /// after an await was overtaken (by sign-out or a newer attempt) and must not change state.
    private var generation = 0
    /// A relay restart is running; a second one would only make the player reload twice.
    private var restartingRelay = false

    /// eeper's local CA, built into the app (apple/README.md says how to add it).
    let anchors: [SecCertificate] = {
        guard let url = Bundle.main.url(forResource: "eeper-ca", withExtension: "pem"),
              let pem = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return PinnedTrust.certificates(pem: pem)
    }()

    var savedHost: String {
        UserDefaults.standard.string(forKey: "host")
            ?? (Bundle.main.object(forInfoDictionaryKey: "EeperDefaultHost") as? String ?? "")
    }

    var selectedCamera: Camera? { cameras.first { $0.id == selectedCameraID } }

    /// The URL the player should be playing, or nil when it should be stopped. When the
    /// gating state is unknown (no answer yet, or an older eeper), this tries to play: it is
    /// better to try and show "Reconnecting" than to hide a camera that might be live.
    var streamURL: URL? {
        guard let proxy, let id = selectedCameraID else { return nil }
        if status?.pausedForEmptyCrib == true { return nil }
        return proxy.streamURL(cameraID: id)
    }

    // MARK: sign-in

    /// At launch: sign in with the saved token, or show the sign-in screen.
    func resume() async {
        guard let host = UserDefaults.standard.string(forKey: "host"),
              let url = EeperClient.serverURL(from: host),
              let token = Keychain.token
        else {
            phase = .setup
            return
        }
        await connect(url: url, token: token, isNewSignIn: false)
    }

    func signIn(host: String, token: String) async {
        message = nil
        guard !anchors.isEmpty else {
            message = "This build does not include your eeper certificate. See apple/README.md in the eeper repository."
            return
        }
        guard let url = EeperClient.serverURL(from: host) else {
            message = "Enter the eeper address, for example eeper.example.ts.net."
            return
        }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            message = "Paste the token from eeper: Settings, TV access."
            return
        }
        await connect(url: url, token: token, isNewSignIn: true)
    }

    func retry() async {
        await resume()
    }

    func signOut() {
        generation += 1
        pollTask?.cancel()
        proxy?.stop()
        proxy = nil
        client = nil
        Keychain.token = nil
        cameras = []
        status = nil
        message = nil
        busy = false
        phase = .setup
    }

    /// The app came to the front. The relay is checked, because the system can take back
    /// the socket of a suspended app without telling it.
    func becameActive() async {
        guard phase == .main else { return }
        if client == nil {
            await retry()
            return
        }
        // Restart only if the relay that was checked is still the current one: a restart
        // from onFailure may have finished during the check. (Two nils count as the same.)
        let checked = proxy
        let answers = await checked?.isAnswering() ?? false
        if !answers, proxy === checked { await restartRelay() }
        await refreshStatus()
    }

    func select(_ cameraID: Int) {
        selectedCameraID = cameraID
        UserDefaults.standard.set(cameraID, forKey: "camera")
    }

    /// The camera chosen in the menu when it is in the list, else the one showing, else the first.
    private func pickCamera() {
        let remembered = UserDefaults.standard.object(forKey: "camera") as? Int
        let pick: Int?
        if let remembered, cameras.contains(where: { $0.id == remembered }) {
            pick = remembered
        } else if cameras.contains(where: { $0.id == selectedCameraID }) {
            pick = selectedCameraID
        } else {
            pick = cameras.first?.id
        }
        if pick != selectedCameraID { selectedCameraID = pick }
    }

    private func connect(url: URL, token: String, isNewSignIn: Bool) async {
        generation += 1
        let attempt = generation
        busy = true
        defer { if attempt == generation { busy = false } }
        let client = EeperClient(baseURL: url, token: token, anchors: anchors)
        do {
            let cameras = try await client.cameras().filter(\.enabled)
            guard attempt == generation else { return }
            if isNewSignIn {
                UserDefaults.standard.set(EeperClient.address(of: url), forKey: "host")
                Keychain.token = token
            }
            let proxy = makeRelay(client)
            try await proxy.start()
            guard attempt == generation else {
                proxy.stop()
                return
            }
            self.proxy?.stop()
            self.client = client
            self.proxy = proxy
            self.cameras = cameras
            pickCamera()
            message = nil
            phase = .main
            startPolling()
        } catch EeperError.unauthorized {
            guard attempt == generation else { return }
            Keychain.token = nil
            message = EeperError.unauthorized.errorDescription
            phase = .setup
        } catch {
            guard attempt == generation else { return }
            message = Self.describe(error)
            // A saved sign-in that cannot reach eeper right now (Tailscale still starting,
            // the Pi rebooting) stays signed in, offers Try again, and retries by itself.
            // With a client already signed in (a failed Try again), its polling goes on.
            phase = isNewSignIn ? .setup : .main
            if !isNewSignIn, self.client == nil { retryLater() }
        }
    }

    private func retryLater() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.phase == .main, self.client == nil else { return }
            await self.resume()
        }
    }

    // MARK: relay

    private func makeRelay(_ client: EeperClient) -> HLSProxy {
        HLSProxy(client: client) { [weak self] failed in
            Task { @MainActor in
                // A late report from a relay that was already replaced changes nothing.
                guard let self, self.proxy === failed else { return }
                await self.restartRelay()
            }
        }
    }

    /// Replaces a relay that failed (or never started) with a new one on a new port. The
    /// player follows, because `streamURL` changes.
    private func restartRelay() async {
        guard let client, !restartingRelay else { return }
        restartingRelay = true
        defer { restartingRelay = false }
        let attempt = generation
        proxy?.stop()
        proxy = nil
        let proxy = makeRelay(client)
        do {
            try await proxy.start()
        } catch {
            guard attempt == generation else { return }
            message = Self.describe(error)
            return
        }
        guard attempt == generation, self.client === client else {
            proxy.stop()
            return
        }
        self.proxy = proxy
    }

    // MARK: gating

    /// "Start anyway": stream for 30 minutes although the crib reads empty.
    func startAnyway() async {
        guard let client, !busy else { return }
        let attempt = generation
        busy = true
        defer { if attempt == generation { busy = false } }
        do {
            let status = try await client.startAnyway()
            guard attempt == generation else { return }
            self.status = status
            message = nil
        } catch {
            guard attempt == generation else { return }
            message = Self.describe(error)
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshStatus()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func refreshStatus() async {
        guard let client else { return }
        let attempt = generation
        do {
            // The list is read every time, so a camera that was removed or added shows up.
            let cameras = try await client.cameras().filter(\.enabled)
            let status: StreamingStatus?
            do {
                status = try await client.streamingStatus()
            } catch EeperError.server(404) {
                status = nil // an eeper without presence gating (lite mode): just play
            }
            guard attempt == generation else { return }
            if cameras != self.cameras { self.cameras = cameras }
            pickCamera()
            self.status = status
            message = nil
        } catch EeperError.unauthorized {
            guard attempt == generation else { return }
            signOut()
            message = EeperError.unauthorized.errorDescription
            return
        } catch {
            // Sign-out or a new sign-in cancelled this poll: not an error to show.
            guard attempt == generation, !Task.isCancelled else { return }
            message = Self.describe(error)
        }
        // A relay that could not be restarted is tried again on every poll.
        if proxy == nil, self.client === client, attempt == generation { await restartRelay() }
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
