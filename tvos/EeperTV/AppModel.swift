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

    /// eeper's local CA, built into the app (tvos/README.md says how to add it).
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
            message = "This build does not include your eeper certificate. See tvos/README.md in the eeper repository."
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

    /// The app came to the front.
    func becameActive() async {
        guard phase == .main else { return }
        if client == nil {
            await retry()
        } else {
            if proxy == nil { await restartRelay() }
            await refreshStatus()
        }
    }

    func select(_ cameraID: Int) {
        selectedCameraID = cameraID
        UserDefaults.standard.set(cameraID, forKey: "camera")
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
            let remembered = UserDefaults.standard.integer(forKey: "camera")
            selectedCameraID = (cameras.first { $0.id == remembered } ?? cameras.first)?.id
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
            phase = isNewSignIn ? .setup : .main
            if !isNewSignIn { retryLater() }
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
        HLSProxy(client: client) { [weak self] in
            Task { @MainActor in await self?.restartRelay() }
        }
    }

    /// Replaces a relay that failed (or never started) with a new one on a new port. The
    /// player follows, because `streamURL` changes.
    private func restartRelay() async {
        guard let client else { return }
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
        busy = true
        defer { busy = false }
        do {
            status = try await client.startAnyway()
            message = nil
        } catch {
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
            if !cameras.contains(where: { $0.id == selectedCameraID }) {
                selectedCameraID = cameras.first?.id
            }
            self.status = status
            message = nil
        } catch EeperError.unauthorized {
            guard attempt == generation else { return }
            signOut()
            message = EeperError.unauthorized.errorDescription
        } catch {
            // Sign-out or a new sign-in cancelled this poll: not an error to show.
            guard attempt == generation, !Task.isCancelled else { return }
            message = Self.describe(error)
        }
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
