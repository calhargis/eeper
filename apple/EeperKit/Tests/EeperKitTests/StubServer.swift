// SPDX-License-Identifier: MIT

@testable import EeperKit
import Foundation

/// A fake eeper server: a URLProtocol that records each request and answers it.
final class StubServer: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var contentType = "application/json"
        var body = Data()
        /// Fail the request instead of answering it, as when eeper cannot be reached.
        var failure: URLError.Code?
        /// Keep the answer back until `releaseHeld()`, so a test can act while it is in flight.
        var hold = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var seen: [URLRequest] = []
    nonisolated(unsafe) private static var seenBodies: [Data] = []
    nonisolated(unsafe) private static var held: [@Sendable () -> Void] = []
    nonisolated(unsafe) private static var host = "eeper.test"

    /// - Parameter host: the fake eeper's name, ending in `eeper.test`. A test whose model
    ///   polls in the background passes a name of its own: a request that started in the
    ///   test before can arrive late, and with another name it is failed, not recorded.
    static func reset(host: String = "eeper.test") {
        lock.lock()
        defer { lock.unlock() }
        replies = [:]
        seen = []
        seenBodies = []
        held = []
        self.host = host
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

    /// Sends the answers that `hold` kept back.
    static func releaseHeld() {
        lock.lock()
        let answers = held
        held = []
        lock.unlock()
        answers.forEach { $0() }
    }

    static func client(token: String = "tkn") -> EeperClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        lock.lock()
        let host = self.host
        lock.unlock()
        return EeperClient(
            baseURL: URL(string: "https://\(host)")!,
            token: token,
            configuration: configuration,
            delegate: nil
        )
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix("eeper.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        Self.lock.lock()
        guard request.url?.host == Self.host else {
            Self.lock.unlock()
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        Self.seen.append(request)
        Self.seenBodies.append(body)
        let reply = Self.replies[request.url?.path ?? ""] ?? Reply(status: 404, contentType: "text/plain", body: Data())
        if reply.hold { Self.held.append { self.answer(reply) } }
        Self.lock.unlock()
        if !reply.hold { answer(reply) }
    }

    private func answer(_ reply: Reply) {
        if let failure = reply.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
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
