@testable import EeperKit
import Foundation

/// A fake eeper server: a URLProtocol that records each request and answers it.
final class StubServer: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var contentType = "application/json"
        var body = Data()
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var seen: [URLRequest] = []

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        replies = [:]
        seen = []
    }

    /// Answer requests whose path is `path` with `reply`.
    static func on(_ path: String, _ reply: Reply) {
        lock.lock()
        defer { lock.unlock() }
        replies[path] = reply
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    static func client(token: String = "tkn") -> EeperClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return EeperClient(
            baseURL: URL(string: "https://eeper.test")!,
            token: token,
            configuration: configuration,
            delegate: nil
        )
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "eeper.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.seen.append(request)
        let reply = Self.replies[request.url?.path ?? ""] ?? Reply(status: 404, contentType: "text/plain", body: Data())
        Self.lock.unlock()
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": reply.contentType]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
