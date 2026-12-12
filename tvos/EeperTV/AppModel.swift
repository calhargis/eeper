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
    private var proxy: HLSProxy?
    private var pollTask: Task<Void, Never>?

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
        pollTask?.cancel()
        proxy?.stop()
        proxy = nil
        client = nil
        Keychain.token = nil
        cameras = []
        status = nil
        message = nil
        phase = .setup
    }

    func select(_ cameraID: Int) {
        selectedCameraID = cameraID
        UserDefaults.standard.set(cameraID, forKey: "camera")
    }

    private func connect(url: URL, token: String, isNewSignIn: Bool) async {
        busy = true
        defer { busy = false }
        let client = EeperClient(baseURL: url, token: token, anchors: anchors)
        do {
            let cameras = try await client.cameras().filter(\.enabled)
            if isNewSignIn {
                UserDefaults.standard.set(url.host, forKey: "host")
                Keychain.token = token
            }
            proxy?.stop()
            let proxy = HLSProxy(client: client)
            try await proxy.start()
            self.client = client
            self.proxy = proxy
            self.cameras = cameras
            let remembered = UserDefaults.standard.integer(forKey: "camera")
            selectedCameraID = (cameras.first { $0.id == remembered } ?? cameras.first)?.id
            message = nil
            phase = .main
            startPolling()
        } catch EeperError.unauthorized {
            Keychain.token = nil
            message = EeperError.unauthorized.errorDescription
            phase = .setup
        } catch {
            message = Self.describe(error)
            // A saved sign-in that cannot reach eeper right now (Tailscale still starting,
            // the Pi rebooting) stays signed in and offers to retry.
            phase = isNewSignIn ? .setup : .main
        }
    }

    // MARK: gating

    /// "Start anyway": stream for 30 minutes although the crib reads empty.
    func startAnyway() async {
        guard let client else { return }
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
        do {
            status = try await client.streamingStatus()
            if cameras.isEmpty {
                cameras = try await client.cameras().filter(\.enabled)
                selectedCameraID = selectedCameraID ?? cameras.first?.id
            }
            message = nil
        } catch EeperError.unauthorized {
            signOut()
            message = EeperError.unauthorized.errorDescription
        } catch {
            message = Self.describe(error)
        }
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
