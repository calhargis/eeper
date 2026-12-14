// SPDX-License-Identifier: MIT

@testable import EeperKit
import XCTest

/// The relay must forward camera HLS paths under its secret prefix, and nothing else.
final class ProxyRouteTests: XCTestCase {
    private let secret = "s3cret"

    private func route(_ target: String, method: String = "GET") -> ProxyRoute? {
        ProxyRoute(requestHead: "\(method) \(target) HTTP/1.1\r\nHost: localhost\r\n", secret: secret)
    }

    func testMapsTheMasterPlaylist() {
        let r = route("/s3cret/cameras/1/hls/stream.m3u8")
        XCTAssertEqual(r?.upstreamPath, "api/v1/cameras/1/hls/stream.m3u8")
        XCTAssertNil(r?.query)
        XCTAssertEqual(r?.isHead, false)
    }

    func testKeepsTheSessionQueryForSegments() {
        let r = route("/s3cret/cameras/12/hls/hls/segment.m4s?id=Ab_9-z&n=17")
        XCTAssertEqual(r?.upstreamPath, "api/v1/cameras/12/hls/hls/segment.m4s")
        XCTAssertEqual(r?.query, "id=Ab_9-z&n=17")
    }

    func testAcceptsHead() {
        XCTAssertEqual(route("/s3cret/cameras/1/hls/stream.m3u8", method: "HEAD")?.isHead, true)
    }

    func testRefusesAnythingElse() {
        let refused = [
            "/cameras/1/hls/stream.m3u8", // no secret
            "/wrong/cameras/1/hls/stream.m3u8", // wrong secret
            "/s3cret/cameras/1/webrtc",
            "/s3cret/cameras/x/hls/stream.m3u8",
            "/s3cret/cameras/1/hls/",
            "/s3cret/cameras/1/hls/../../streaming/override",
            "/s3cret/cameras/1/hls/./stream.m3u8",
            "/s3cret/cameras/1/hls/%2e%2e/x",
            "/s3cret/cameras/1/hls//stream.m3u8",
            "/s3cret/cameras/1/hls/stream.m3u8?src=x#frag",
            "/s3cret/cameras/1/hls/stream.m3u8?x=%0d%0a",
            "/s3cret/tokens",
            "/s3cret/cameras/١/hls/stream.m3u8", // non-ASCII digit
        ]
        for target in refused {
            XCTAssertNil(route(target), target)
        }
        XCTAssertNil(route("/s3cret/cameras/1/hls/stream.m3u8", method: "POST"))
        XCTAssertNil(ProxyRoute(requestHead: "GET /s3cret/cameras/1/hls/stream.m3u8", secret: secret))
        XCTAssertNil(ProxyRoute(requestHead: "GET /s3cret/cameras/1/hls/stream.m3u8 HTTP/1.1", secret: ""))
    }
}
