// SPDX-License-Identifier: MIT

import Foundation
import Network

/// A small HTTP server on the device's loopback interface that relays eeper's HLS stream to
/// AVPlayer.
///
/// Why it exists: AVPlayer cannot add the API token to its requests, and it trusts only
/// certificates the system trusts, while eeper's certificate comes from the install's own CA.
/// So AVPlayer reads plain HTTP from 127.0.0.1, which never leaves the device, and this relay
/// fetches each request from eeper over HTTPS, pinned to eeper's CA and signed in with the
/// token. Everything stays within public API, and nothing has to be installed on the TV.
///
/// The relay forwards only camera HLS paths, and only under a random per-launch prefix:
/// another app on the same device could find the port, but not the prefix. It binds exactly
/// 127.0.0.1 without address reuse, so another app cannot bind the same address and port to
/// read the requests (and the prefix) meant for the relay.
public final class HLSProxy: @unchecked Sendable {
    private let client: EeperClient
    private let onFailure: @Sendable (HLSProxy) -> Void
    private let queue = DispatchQueue(label: "eeper.hls-relay")
    private var listener: NWListener?
    private let lock = NSLock()
    private var boundPort: UInt16 = 0
    let secret: String

    /// - Parameter onFailure: called (on a background queue) with this relay if its listener
    ///   fails after it started, for example when the system takes back the socket of a
    ///   suspended app. The relay is then dead: start a new one.
    public init(client: EeperClient, secret: String = HLSProxy.makeSecret(), onFailure: @escaping @Sendable (HLSProxy) -> Void = { _ in }) {
        self.client = client
        self.secret = secret
        self.onFailure = onFailure
    }

    deinit {
        listener?.cancel()
    }

    public static func makeSecret() -> String {
        (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }

    public var port: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return boundPort
    }

    /// Starts listening on an ephemeral port on 127.0.0.1, and returns once it is ready.
    public func start() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = Once()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    // Kept in the same step as the port, so a failure right after this is
                    // seen by lost() as the current listener.
                    self?.keep(listener)
                    resumed.run { continuation.resume() }
                case let .failed(error), let .waiting(error):
                    // A loopback listener that waits has nothing to wait for: treat it as failed.
                    if resumed.run({ continuation.resume(throwing: error) }) {
                        listener.cancel()
                    } else {
                        self?.lost(listener)
                    }
                case .cancelled:
                    resumed.run { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func keep(_ listener: NWListener) {
        lock.lock()
        defer { lock.unlock() }
        self.listener = listener
        boundPort = listener.port?.rawValue ?? 0
    }

    /// Whether this relay still answers on its port. The system can take back the socket of
    /// a suspended app without a state change, so the app checks this when it comes back. The
    /// check uses the secret prefix, so another server that got the port does not pass it.
    public func isAnswering() async -> Bool {
        await answers(at: port)
    }

    /// Whether the server on `port` answers this relay's self-check.
    func answers(at port: UInt16) async -> Bool {
        guard port != 0 else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/\(secret)/ping")!)
            return (response as? HTTPURLResponse)?.statusCode == 204
        } catch {
            return false
        }
    }

    /// For tests: the running listener.
    var listenerForTesting: NWListener? {
        lock.lock()
        defer { lock.unlock() }
        return listener
    }

    /// For tests: what a failure of `failed` (by default the running listener) does.
    func failListenerForTesting(_ failed: NWListener? = nil) {
        if let failed = failed ?? listenerForTesting { lost(failed) }
    }

    /// The listener failed after it was ready.
    private func lost(_ failed: NWListener) {
        lock.lock()
        let current = listener === failed
        if current { listener = nil }
        lock.unlock()
        failed.cancel()
        if current { onFailure(self) }
    }

    public func stop() {
        lock.lock()
        let listener = self.listener
        self.listener = nil
        lock.unlock()
        listener?.cancel()
    }

    /// The URL AVPlayer plays for a camera.
    public func streamURL(cameraID: Int) -> URL {
        URL(string: "http://127.0.0.1:\(port)/\(secret)/cameras/\(cameraID)/hls/stream.m3u8")!
    }

    // MARK: connections

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        readHead(connection, buffer: Data())
    }

    private func readHead(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.handle(String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection)
            } else if error != nil || isComplete || buffer.count > 16384 {
                connection.cancel()
            } else {
                self.readHead(connection, buffer: buffer)
            }
        }
    }

    private func handle(_ head: String, on connection: NWConnection) {
        // The self-check from isAnswering(): answered here, never sent to eeper.
        if head.hasPrefix("GET /\(secret)/ping HTTP/1.") {
            respond(connection, status: 204, contentType: "text/plain", body: Data(), headOnly: false)
            return
        }
        guard let route = ProxyRoute(requestHead: head, secret: secret) else {
            respond(connection, status: 404, contentType: "text/plain", body: Data("Not found".utf8), headOnly: false)
            return
        }
        let client = self.client
        Task {
            do {
                let (data, response) = try await client.relay(path: route.upstreamPath, query: route.query)
                let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
                self.respond(connection, status: response.statusCode, contentType: contentType, body: data, headOnly: route.isHead)
            } catch {
                self.respond(connection, status: 502, contentType: "text/plain", body: Data("eeper is unreachable".utf8), headOnly: route.isHead)
            }
        }
    }

    private func respond(_ connection: NWConnection, status: Int, contentType: String, body: Data, headOnly: Bool) {
        let reason = status == 200 ? "OK" : status == 204 ? "No Content" : status == 404 ? "Not Found" : "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        if !headOnly { out.append(body) }
        connection.send(content: out, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Which eeper path a relay request maps to, or nil when the relay must refuse it.
///
/// Accepted: `GET` or `HEAD` of `/<secret>/cameras/<digits>/hls/<path>`, where every path
/// segment is plain ASCII letters, digits, `.`, `_` or `-` (never `.` or `..`), and the query
/// holds only URL-safe characters. eeper's own route then allows just the four HLS files.
struct ProxyRoute: Equatable {
    let upstreamPath: String
    let query: String?
    let isHead: Bool

    init?(requestHead: String, secret: String) {
        guard let requestLine = requestHead.components(separatedBy: "\r\n").first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        guard parts[0] == "GET" || parts[0] == "HEAD" else { return nil }
        let target = String(parts[1])
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(pieces[0])
        let query = pieces.count > 1 ? String(pieces[1]) : nil

        let prefix = "/\(secret)/"
        guard !secret.isEmpty, path.hasPrefix(prefix) else { return nil }
        let rest = String(path.dropFirst(prefix.count))
        guard Self.isCameraHLSPath(rest) else { return nil }
        if let query, !query.unicodeScalars.allSatisfy(Self.queryCharacters.contains) { return nil }

        upstreamPath = "api/v1/" + rest
        self.query = (query?.isEmpty ?? true) ? nil : query
        isHead = parts[0] == "HEAD"
    }

    private static let segmentCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
    )
    private static let queryCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-=&"
    )

    static func isCameraHLSPath(_ path: String) -> Bool {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count >= 4,
              segments[0] == "cameras",
              !segments[1].isEmpty, segments[1].unicodeScalars.allSatisfy({ ("0" ... "9").contains($0) }),
              segments[2] == "hls"
        else { return false }
        return segments[3...].allSatisfy { segment in
            !segment.isEmpty && segment != "." && segment != ".."
                && segment.unicodeScalars.allSatisfy(segmentCharacters.contains)
        }
    }
}

/// Runs a closure at most once, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    /// Returns true if this call ran the closure.
    @discardableResult
    func run(_ body: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return false }
        done = true
        body()
        return true
    }
}
