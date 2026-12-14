// SPDX-License-Identifier: MIT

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
    nonisolated(unsafe) private static var seenBodies: [Data] = []

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        replies = [:]
        seen = []
        seenBodies = []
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

    /// The request bodies, in order. URLSession hands a URLProtocol the body as a stream.
    static var bodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return seenBodies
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
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        Self.lock.lock()
        Self.seen.append(request)
        Self.seenBodies.append(body)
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

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
