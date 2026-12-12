@testable import EeperKit
import XCTest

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
        let (data, response) = try await local.data(from: URL(string: "http://localhost:\(proxy.port)\(path)")!)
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

    func testStreamURLUsesLocalhostAndTheSecret() {
        XCTAssertEqual(
            proxy.streamURL(cameraID: 3).absoluteString,
            "http://localhost:\(proxy.port)/s3cret/cameras/3/hls/stream.m3u8"
        )
    }
}
