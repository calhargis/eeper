// SPDX-License-Identifier: MIT

@testable import EeperKit
import Network
import XCTest

/// Collects values from any thread.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ObjectIdentifier?] = []
    func add(_ value: ObjectIdentifier?) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(value)
    }

    var values: [ObjectIdentifier?] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

/// The relay end to end: a real loopback listener, a real HTTP client, a fake eeper.
final class HLSProxyTests: XCTestCase {
    private var proxy: HLSProxy!
    private let local = URLSession(configuration: .ephemeral)

    override func setUp() async throws {
        StubServer.reset()
        proxy = HLSProxy(client: StubServer.client(token: "tkn"), secret: "s3cret")
        try await proxy.start()
    }

    override func tearDown() {
        proxy.stop()
    }

    private func get(_ path: String) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await local.data(from: URL(string: "http://127.0.0.1:\(proxy.port)\(path)")!)
        return (data, response as! HTTPURLResponse)
    }

    func testRelaysAPlaylistWithTheToken() async throws {
        StubServer.on("/api/v1/cameras/1/hls/stream.m3u8", .init(
            contentType: "application/vnd.apple.mpegurl",
            body: Data("#EXTM3U\nhls/playlist.m3u8?id=abc\n".utf8)
        ))
        let (data, response) = try await get("/s3cret/cameras/1/hls/stream.m3u8")
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "application/vnd.apple.mpegurl")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "#EXTM3U\nhls/playlist.m3u8?id=abc\n")
        let upstream = try XCTUnwrap(StubServer.requests.first)
        XCTAssertEqual(upstream.url?.absoluteString, "https://eeper.test/api/v1/cameras/1/hls/stream.m3u8")
        XCTAssertEqual(upstream.value(forHTTPHeaderField: "Authorization"), "Bearer tkn")
    }

    func testRelaysASegmentWithItsQuery() async throws {
        let bytes = Data((0 ..< 200_000).map { UInt8(truncatingIfNeeded: $0) })
        StubServer.on("/api/v1/cameras/1/hls/hls/segment.m4s", .init(contentType: "video/mp4", body: bytes))
        let (data, response) = try await get("/s3cret/cameras/1/hls/hls/segment.m4s?id=abc&n=7")
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(StubServer.requests.first?.url?.query, "id=abc&n=7")
    }

    func testPassesOnEeperStatusCodes() async throws {
        StubServer.on("/api/v1/cameras/1/hls/stream.m3u8", .init(status: 503, body: Data(#"{"detail":"x"}"#.utf8)))
        let (_, response) = try await get("/s3cret/cameras/1/hls/stream.m3u8")
        XCTAssertEqual(response.statusCode, 503)
    }

    func testRefusesWithoutTheSecretAndNeverCallsEeper() async throws {
        let (_, response) = try await get("/cameras/1/hls/stream.m3u8")
        XCTAssertEqual(response.statusCode, 404)
        let (_, other) = try await get("/s3cret/tokens")
        XCTAssertEqual(other.statusCode, 404)
        XCTAssertTrue(StubServer.requests.isEmpty)
    }

    func testStreamURLUsesLoopbackIPv4AndTheSecret() {
        XCTAssertEqual(
            proxy.streamURL(cameraID: 3).absoluteString,
            "http://127.0.0.1:\(proxy.port)/s3cret/cameras/3/hls/stream.m3u8"
        )
    }

    /// Only 127.0.0.1 is bound, so the IPv6 loopback address on the same port is not the relay.
    func testListensOnlyOnLoopbackIPv4() async {
        do {
            _ = try await local.data(from: URL(string: "http://[::1]:\(proxy.port)/s3cret/cameras/1/hls/stream.m3u8")!)
            XCTFail("the relay answered on ::1")
        } catch {
            XCTAssertTrue(StubServer.requests.isEmpty)
        }
    }

    /// A relay that is dropped without stop() must not keep its port open. (An orphaned
    /// listener accepts the connection and never answers, so a timeout does not count.)
    func testDroppedRelayStopsListening() async throws {
        var other: HLSProxy? = HLSProxy(client: StubServer.client(), secret: "s3cret")
        try await other?.start()
        let port = try XCTUnwrap(other?.port)
        other = nil
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        let quick = URLSession(configuration: configuration)
        let url = URL(string: "http://127.0.0.1:\(port)/s3cret/cameras/1/hls/stream.m3u8")!
        var code: URLError.Code?
        for _ in 0 ..< 20 where code != .cannotConnectToHost {
            do {
                _ = try await quick.data(from: url)
                code = nil
            } catch {
                code = (error as? URLError)?.code
            }
            if code != .cannotConnectToHost { try await Task.sleep(for: .milliseconds(50)) }
        }
        XCTAssertEqual(code, .cannotConnectToHost, "the dropped relay still holds its port")
    }

    /// A failure of the running listener is reported once, with the relay, and frees the port.
    /// A late report for a listener that is no longer current, or one after stop(), is not.
    func testListenerFailureIsReportedOnce() async throws {
        let reports = Counter()
        let other = HLSProxy(client: StubServer.client(), secret: "s3cret") { failed in reports.add(ObjectIdentifier(failed)) }
        try await other.start()
        let failing = try XCTUnwrap(other.listenerForTesting)
        other.failListenerForTesting(failing)
        other.failListenerForTesting(failing)
        XCTAssertEqual(reports.values, [ObjectIdentifier(other)])
        let answering = await other.isAnswering()
        XCTAssertFalse(answering)

        let stopped = HLSProxy(client: StubServer.client(), secret: "s3cret") { _ in reports.add(nil) }
        try await stopped.start()
        let stoppedListener = try XCTUnwrap(stopped.listenerForTesting)
        stopped.stop()
        stopped.failListenerForTesting(stoppedListener)
        XCTAssertEqual(reports.values.count, 1, "a stopped relay must not report a failure")
    }

    /// Only the relay that knows the secret passes the self-check: a server on the port that
    /// answers 404 (here, a relay with another secret) does not.
    func testSelfCheckNeedsTheSecret() async throws {
        let (_, ping) = try await get("/s3cret/ping")
        XCTAssertEqual(ping.statusCode, 204)
        let (_, other) = try await get("/wrong/ping")
        XCTAssertEqual(other.statusCode, 404)
        let stranger = HLSProxy(client: StubServer.client(), secret: "wrong")
        let strangerPasses = await stranger.answers(at: proxy.port)
        XCTAssertFalse(strangerPasses, "a 404 from someone else's server must not count")
        let ownPasses = await proxy.answers(at: proxy.port)
        XCTAssertTrue(ownPasses)
        XCTAssertTrue(StubServer.requests.isEmpty, "the self-check must not reach eeper")
    }

    func testIsAnsweringUntilStopped() async {
        let answering = await proxy.isAnswering()
        XCTAssertTrue(answering)
        XCTAssertTrue(StubServer.requests.isEmpty, "the self-test must not reach eeper")
        proxy.stop()
        let afterStop = await proxy.isAnswering()
        XCTAssertFalse(afterStop)
    }
}
