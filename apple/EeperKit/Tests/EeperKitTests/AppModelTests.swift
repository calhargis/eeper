// SPDX-License-Identifier: MIT

@testable import EeperKit
import XCTest

/// A token store and a settings store that forget everything when the test ends.
private final class MemoryTokenStore: TokenStore {
    var token: String?
}

private final class MemorySettingsStore: SettingsStore {
    var host: String?
    var camera: Int?
}

/// UserDefaults that record what is saved under which name, and write no file.
private final class RecordingDefaults: UserDefaults {
    var values: [String: Any] = [:]
    override func object(forKey defaultName: String) -> Any? { values[defaultName] }
    override func string(forKey defaultName: String) -> String? { values[defaultName] as? String }
    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
}

/// The session model against a fake eeper, with a real loopback relay.
@MainActor
final class AppModelTests: XCTestCase {
    private var settings: MemorySettingsStore!
    private var tokens: MemoryTokenStore!
    private var model: AppModel!

    private static let unauthorized = "eeper did not accept this token. Create a new one in eeper: Settings, TV access."
    private static let emptyCrib = Data("""
    {"enabled":true,"available":true,"streaming":false,"reason":"no_presence","override_until":null}
    """.utf8)
    private static let overridden = Data("""
    {"enabled":true,"available":true,"streaming":true,"reason":"override","override_until":"2026-12-12T03:26:54Z"}
    """.utf8)

    override func setUp() async throws {
        // The model polls in the background, so each test gets a fake eeper of its own.
        StubServer.reset(host: "\(UUID().uuidString.lowercased()).eeper.test")
        settings = MemorySettingsStore()
        tokens = MemoryTokenStore()
        model = makeModel()
    }

    override func tearDown() async throws {
        StubServer.releaseHeld()
        await end(model)
    }

    /// Signs out, which stops the relay, and waits for the polling to end.
    private func end(_ model: AppModel) async {
        model.signOut()
        await model.pollTaskForTesting?.value
    }

    private func makeModel(anchors: String = TestCertificates.eeperCA, deviceName: String = "this device") -> AppModel {
        AppModel(
            anchors: PinnedTrust.certificates(pem: anchors),
            defaultHost: "default.test",
            tokens: tokens,
            settings: settings,
            deviceName: deviceName
        ) { _, token in StubServer.client(token: token) }
    }

    /// The camera list as eeper sends it. Camera 9 is disabled, so the app must not show it.
    private static func cameraList(_ ids: [Int]) -> Data {
        let cameras = ids.map { #"{"id":\#($0),"name":"Camera \#($0)","enabled":\#($0 != 9),"has_audio":true,"online":true}"# }
        return Data("[\(cameras.joined(separator: ","))]".utf8)
    }

    private func serveCameras(_ ids: [Int] = [1]) {
        StubServer.on("/api/v1/cameras", .init(body: Self.cameraList(ids)))
    }

    private func signIn() async {
        await model.signIn(host: "eeper.test", token: "tkn")
        XCTAssertEqual(model.phase, .main)
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0 ..< 200 where !condition() {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(condition(), "timed out waiting until \(what)")
    }

    // MARK: sign-in

    func testSignInSavesTheAddressAndTokenAndPlays() async throws {
        serveCameras([9, 1, 2])
        XCTAssertEqual(model.savedHost, "default.test")
        await model.signIn(host: " https://eeper.test/ ", token: " tkn\n")
        XCTAssertEqual(model.phase, .main)
        XCTAssertEqual(model.cameras.map(\.id), [1, 2], "a disabled camera is not offered")
        XCTAssertEqual(model.selectedCamera?.name, "Camera 1")
        XCTAssertNil(model.message)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(tokens.token, "tkn")
        XCTAssertEqual(settings.host, "eeper.test")
        XCTAssertEqual(model.savedHost, "eeper.test")
        XCTAssertEqual(StubServer.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tkn")
        let relay = try XCTUnwrap(model.relayForTesting)
        XCTAssertEqual(model.streamURL, relay.streamURL(cameraID: 1))
        let answering = await relay.isAnswering()
        XCTAssertTrue(answering)
    }

    /// The gating status answers 404 on an eeper without presence gating: the app just plays.
    func testAnEeperWithoutGatingJustPlays() async {
        serveCameras()
        await signIn()
        await model.refreshStatus()
        XCTAssertNil(model.status)
        XCTAssertNil(model.message)
        XCTAssertNotNil(model.streamURL)
    }

    func testResumeUsesTheSavedSignIn() async {
        await model.resume()
        XCTAssertEqual(model.phase, .setup, "nothing saved: show the sign-in screen")
        XCTAssertTrue(StubServer.requests.isEmpty)

        serveCameras()
        settings.host = "eeper.test"
        tokens.token = "saved"
        await model.resume()
        XCTAssertEqual(model.phase, .main)
        XCTAssertNotNil(model.streamURL)
        XCTAssertEqual(StubServer.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer saved")
    }

    func testSignInAsksForWhatIsMissingBeforeItCallsEeper() async {
        await model.signIn(host: "http://eeper.test", token: "tkn")
        XCTAssertEqual(model.message, "Enter the eeper address, for example eeper.example.ts.net.")
        await model.signIn(host: "eeper.test", token: "  ")
        XCTAssertEqual(model.message, "Paste the token from eeper: Settings, TV access.")

        let withoutCA = makeModel(anchors: "")
        await withoutCA.signIn(host: "eeper.test", token: "tkn")
        XCTAssertEqual(withoutCA.message?.hasPrefix("This build does not include your eeper certificate."), true)

        XCTAssertNotEqual(model.phase, .main)
        XCTAssertNil(tokens.token)
        XCTAssertTrue(StubServer.requests.isEmpty)
    }

    // MARK: a refused token

    func testARefusedTokenStaysOnSignInWithAMessage() async {
        StubServer.on("/api/v1/cameras", .init(status: 401, body: Data(#"{"detail":"Not authenticated"}"#.utf8)))
        await model.signIn(host: "eeper.test", token: "wrong")
        XCTAssertEqual(model.phase, .setup)
        XCTAssertEqual(model.message, Self.unauthorized)
        XCTAssertNil(tokens.token)
        XCTAssertNil(settings.host)
        XCTAssertNil(model.streamURL)
        XCTAssertFalse(model.busy)
    }

    func testARevokedSavedTokenIsForgotten() async {
        StubServer.on("/api/v1/cameras", .init(status: 401))
        settings.host = "eeper.test"
        tokens.token = "revoked"
        await model.resume()
        XCTAssertEqual(model.phase, .setup)
        XCTAssertEqual(model.message, Self.unauthorized)
        XCTAssertNil(tokens.token)
    }

    func testATokenRevokedWhileSignedInSignsOut() async {
        serveCameras()
        await signIn()
        StubServer.on("/api/v1/cameras", .init(status: 401))
        await model.refreshStatus()
        XCTAssertEqual(model.phase, .setup)
        XCTAssertEqual(model.message, Self.unauthorized)
        XCTAssertNil(tokens.token)
        XCTAssertTrue(model.cameras.isEmpty)
        XCTAssertNil(model.streamURL)
        XCTAssertNil(model.relayForTesting)
    }

    // MARK: eeper cannot be reached

    func testUnreachableOnANewSignInStaysOnSignIn() async throws {
        StubServer.on("/api/v1/cameras", .init(failure: .cannotConnectToHost))
        model = makeModel(deviceName: "this iPhone")
        await model.signIn(host: "eeper.test", token: "tkn")
        XCTAssertEqual(model.phase, .setup)
        let message = try XCTUnwrap(model.message)
        XCTAssertTrue(message.hasPrefix("Can't reach eeper. Check that Tailscale is connected on this iPhone."), message)
        XCTAssertNil(tokens.token)
        XCTAssertNil(settings.host)
        XCTAssertNil(model.streamURL)
    }

    /// A saved sign-in survives eeper being away, and Try again works once it is back.
    func testUnreachableOnASavedSignInStaysSignedIn() async throws {
        StubServer.on("/api/v1/cameras", .init(failure: .timedOut))
        settings.host = "eeper.test"
        tokens.token = "saved"
        await model.resume()
        XCTAssertEqual(model.phase, .main)
        let message = try XCTUnwrap(model.message)
        XCTAssertTrue(message.hasPrefix("Can't reach eeper."), message)
        XCTAssertFalse(message.contains("Apple TV"), "only the Apple TV app names the Apple TV")
        XCTAssertEqual(tokens.token, "saved")
        XCTAssertTrue(model.cameras.isEmpty)
        XCTAssertNil(model.streamURL)

        serveCameras()
        await model.retry()
        XCTAssertEqual(model.phase, .main)
        XCTAssertNil(model.message)
        XCTAssertNotNil(model.streamURL)
    }

    // MARK: overtaken work

    func testSignOutOvertakesASignInInFlight() async throws {
        StubServer.on("/api/v1/cameras", .init(body: Self.cameraList([1]), hold: true))
        let attempt = Task { await model.signIn(host: "eeper.test", token: "tkn") }
        try await waitUntil("eeper was asked") { StubServer.requests.count == 1 }
        XCTAssertTrue(model.busy)
        model.signOut()
        StubServer.releaseHeld()
        await attempt.value
        XCTAssertEqual(model.phase, .setup)
        XCTAssertFalse(model.busy)
        XCTAssertNil(tokens.token)
        XCTAssertNil(settings.host)
        XCTAssertTrue(model.cameras.isEmpty)
        XCTAssertNil(model.relayForTesting)
        XCTAssertNil(model.streamURL)
    }

    func testANewerSignInOvertakesAnOlderOne() async throws {
        StubServer.on("/api/v1/cameras", .init(body: Self.cameraList([1]), hold: true))
        let older = Task { await model.signIn(host: "eeper.test", token: "older") }
        try await waitUntil("eeper was asked") { StubServer.requests.count == 1 }
        serveCameras([2])
        await model.signIn(host: "eeper.test", token: "newer")
        let relay = try XCTUnwrap(model.relayForTesting)
        StubServer.releaseHeld()
        await older.value
        XCTAssertEqual(model.phase, .main)
        XCTAssertEqual(tokens.token, "newer")
        XCTAssertEqual(model.cameras.map(\.id), [2])
        XCTAssertTrue(model.relayForTesting === relay, "the older attempt must not replace the relay")
    }

    func testSignOutOvertakesAPollInFlight() async throws {
        serveCameras()
        await signIn()
        StubServer.on("/api/v1/cameras", .init(failure: .timedOut, hold: true))
        let asked = StubServer.requests.count
        let poll = Task { await model.refreshStatus() }
        try await waitUntil("eeper was asked again") { StubServer.requests.count > asked }
        model.signOut()
        StubServer.releaseHeld()
        await poll.value
        await model.pollTaskForTesting?.value
        XCTAssertEqual(model.phase, .setup)
        XCTAssertNil(model.message, "a poll that sign-out overtook has nothing to say")
        XCTAssertTrue(model.cameras.isEmpty)
        XCTAssertNil(model.streamURL)
    }

    // MARK: gating

    func testAnEmptyCribStopsTheStreamUntilStartAnyway() async throws {
        serveCameras()
        StubServer.on("/api/v1/streaming/status", .init(body: Self.emptyCrib))
        await signIn()
        // The first poll starts with the sign-in; the next one is 10 seconds away.
        try await waitUntil("the gating status arrived") { model.status != nil }
        XCTAssertEqual(model.status?.pausedForEmptyCrib, true)
        XCTAssertNotNil(model.relayForTesting, "the relay runs; only the URL is held back")
        XCTAssertNil(model.streamURL)

        StubServer.on("/api/v1/streaming/status", .init(body: Self.overridden))
        StubServer.on("/api/v1/streaming/override", .init(body: Self.overridden))
        await model.startAnyway()
        let index = try XCTUnwrap(StubServer.requests.firstIndex { $0.url?.path == "/api/v1/streaming/override" })
        XCTAssertEqual(StubServer.requests[index].httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: StubServer.bodies[index]) as? [String: Int])
        XCTAssertEqual(body, ["minutes": 30])
        XCTAssertEqual(model.status?.streaming, true)
        XCTAssertNil(model.message)
        XCTAssertFalse(model.busy)
        XCTAssertNotNil(model.streamURL)
    }

    func testAFailedStartAnywayKeepsTheStreamStopped() async throws {
        serveCameras()
        StubServer.on("/api/v1/streaming/status", .init(body: Self.emptyCrib))
        await signIn()
        try await waitUntil("the gating status arrived") { model.status != nil }
        StubServer.on("/api/v1/streaming/override", .init(status: 503))
        await model.startAnyway()
        XCTAssertEqual(model.message, "eeper returned an error (503). Try again in a moment.")
        XCTAssertNil(model.streamURL)
    }

    // MARK: relay

    /// The system can take back the socket of a suspended app without telling it.
    func testADeadRelayIsReplacedWhenTheAppComesBack() async throws {
        serveCameras()
        await signIn()
        let before = try XCTUnwrap(model.streamURL)
        model.relayForTesting?.stop()
        await model.becameActive()
        let after = try XCTUnwrap(model.streamURL)
        XCTAssertNotEqual(after, before, "the player follows the URL, so a new relay needs a new one")
        let answering = await model.relayForTesting?.isAnswering()
        XCTAssertEqual(answering, true)
    }

    func testARelayThatAnswersIsKept() async throws {
        serveCameras()
        await signIn()
        let before = try XCTUnwrap(model.streamURL)
        await model.becameActive()
        XCTAssertEqual(model.streamURL, before)
    }

    func testARelayWhoseListenerFailsIsReplaced() async throws {
        serveCameras()
        await signIn()
        let before = try XCTUnwrap(model.streamURL)
        model.relayForTesting?.failListenerForTesting()
        try await waitUntil("a new relay runs") { model.streamURL != nil && model.streamURL != before }
        let answering = await model.relayForTesting?.isAnswering()
        XCTAssertEqual(answering, true)
    }

    // MARK: camera

    func testTheChosenCameraIsRemembered() async throws {
        serveCameras([1, 2])
        await signIn()
        XCTAssertEqual(model.selectedCameraID, 1)
        model.select(2)
        XCTAssertEqual(settings.camera, 2)
        XCTAssertEqual(model.streamURL, model.relayForTesting?.streamURL(cameraID: 2))

        // The next launch: a new model with the same saved settings and token.
        let next = makeModel()
        await next.resume()
        XCTAssertEqual(next.selectedCameraID, 2)
        await end(next)
    }

    /// The Apple TV app has its address and camera saved under these names, and its token in
    /// this keychain item. A change would make every installed TV sign in again.
    func testTheSavedNamesStayAsTheAppleTVHasThem() {
        let defaults = RecordingDefaults()
        let store = DefaultsSettingsStore(defaults: defaults)
        store.host = "eeper.example.ts.net"
        store.camera = 2
        XCTAssertEqual(defaults.values["host"] as? String, "eeper.example.ts.net")
        XCTAssertEqual(defaults.values["camera"] as? Int, 2)
        XCTAssertEqual(defaults.values.count, 2)
        XCTAssertEqual(store.host, "eeper.example.ts.net")
        XCTAssertEqual(store.camera, 2)

        XCTAssertEqual(KeychainTokenStore().service, "eeper.tv")
        XCTAssertEqual(KeychainTokenStore().account, "api-token")
        XCTAssertEqual(KeychainTokenStore(service: "eeper.phone").service, "eeper.phone")
    }

    func testARememberedCameraThatIsGoneFallsBackToTheFirst() async {
        settings.camera = 7
        serveCameras([1, 2])
        await signIn()
        XCTAssertEqual(model.selectedCameraID, 1)
        serveCameras([2])
        await model.refreshStatus()
        XCTAssertEqual(model.selectedCameraID, 2)
    }
}
