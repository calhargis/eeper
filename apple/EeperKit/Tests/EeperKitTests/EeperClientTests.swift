// SPDX-License-Identifier: MIT

@testable import EeperKit
import XCTest

final class EeperClientTests: XCTestCase {
    override func setUp() {
        StubServer.reset()
    }

    func testServerURLFromWhatPeopleType() {
        XCTAssertEqual(EeperClient.serverURL(from: "eeper.example.ts.net")?.absoluteString, "https://eeper.example.ts.net")
        XCTAssertEqual(EeperClient.serverURL(from: " https://eeper.example.ts.net/ ")?.absoluteString, "https://eeper.example.ts.net")
        XCTAssertNil(EeperClient.serverURL(from: "http://eeper.example.ts.net"), "the token must not travel unencrypted")
        XCTAssertNil(EeperClient.serverURL(from: ""))
        XCTAssertNil(EeperClient.serverURL(from: "https://eeper.example.ts.net/api"))
    }

    func testSavedAddressKeepsThePort() throws {
        for typed in ["eeper.example.ts.net", "eeper.example.ts.net:8443", "https://eeper.example.ts.net:8443/"] {
            let url = try XCTUnwrap(EeperClient.serverURL(from: typed))
            XCTAssertEqual(EeperClient.serverURL(from: EeperClient.address(of: url)), url, typed)
        }
        let url = try XCTUnwrap(EeperClient.serverURL(from: "eeper.example.ts.net:8443"))
        XCTAssertEqual(EeperClient.address(of: url), "eeper.example.ts.net:8443")
    }

    func testCamerasSendsTheTokenAndDecodes() async throws {
        StubServer.on("/api/v1/cameras", .init(body: Data("""
        [{"id":1,"name":"Nursery","codec":"h264","width":1920,"height":1080,"enabled":true,
          "has_audio":true,"online":true,"last_checked":"2026-12-12T02:25:57.156828+00:00"}]
        """.utf8)))
        let cameras = try await StubServer.client(token: "tkn").cameras()
        XCTAssertEqual(cameras, [Camera(id: 1, name: "Nursery", enabled: true, hasAudio: true, online: true)])
        XCTAssertEqual(StubServer.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tkn")
    }

    func testStreamingStatusDecodesTheServerTimestamps() async throws {
        StubServer.on("/api/v1/streaming/status", .init(body: Data("""
        {"enabled":true,"available":true,"streaming":false,"reason":"no_presence",
         "override_until":"2026-12-12T03:26:54.30395+00:00",
         "presence":{"available":true,"present":false,"stale":false,"last_seen":null,"confidence":0.0}}
        """.utf8)))
        let status = try await StubServer.client().streamingStatus()
        XCTAssertTrue(status.pausedForEmptyCrib)
        XCTAssertEqual(status.overrideUntil?.timeIntervalSince1970 ?? 0, 1_797_046_014.304, accuracy: 0.001)
    }

    func testStartAnywayPostsTheMinutes() async throws {
        StubServer.on("/api/v1/streaming/override", .init(body: Data("""
        {"enabled":true,"available":true,"streaming":true,"reason":"override","override_until":"2026-12-12T03:26:54Z"}
        """.utf8)))
        let status = try await StubServer.client().startAnyway(minutes: 30)
        XCTAssertTrue(status.streaming)
        let request = try XCTUnwrap(StubServer.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(StubServer.bodies.first)) as? [String: Int])
        XCTAssertEqual(body, ["minutes": 30])
    }

    func testRevokedTokenIsUnauthorized() async {
        StubServer.on("/api/v1/cameras", .init(status: 401, body: Data(#"{"detail":"Not authenticated"}"#.utf8)))
        do {
            _ = try await StubServer.client().cameras()
            XCTFail("expected unauthorized")
        } catch {
            XCTAssertEqual(error as? EeperError, .unauthorized)
        }
    }

    /// The Apple TV app passes "this Apple TV"; its words on screen must stay as they were.
    func testMessagesNameTheDevice() {
        XCTAssertEqual(
            EeperError.unreachable("timed out").message(device: "this Apple TV"),
            "Can't reach eeper. Check that Tailscale is connected on this Apple TV. (timed out)"
        )
        XCTAssertEqual(
            EeperError.unreachable("timed out").errorDescription,
            "Can't reach eeper. Check that Tailscale is connected on this device. (timed out)"
        )
    }

    func testServerDates() {
        XCTAssertNotNil(parseServerDate("2026-12-12T03:26:54Z"))
        XCTAssertNotNil(parseServerDate("2026-12-12T03:26:54.303950+00:00"))
        XCTAssertNotNil(parseServerDate("2026-12-12T03:26:54.3+00:00"))
        XCTAssertNil(parseServerDate("yesterday"))
    }
}
