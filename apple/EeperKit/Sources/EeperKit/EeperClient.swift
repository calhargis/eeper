// SPDX-License-Identifier: MIT

import Foundation
import Security

/// What can go wrong talking to eeper, in words the person using the app can act on.
public enum EeperError: Error, Equatable, LocalizedError {
    /// The token is wrong or was revoked.
    case unauthorized
    /// No answer from eeper: Tailscale is off, the Pi is down, or the certificate did not match.
    case unreachable(String)
    /// eeper answered with an error status.
    case server(Int)
    /// eeper answered with something that is not what this app expects.
    case badResponse

    public var errorDescription: String? { message(device: "this device") }

    /// The message, naming the device the app runs on: "this Apple TV", "this iPhone".
    public func message(device: String) -> String {
        switch self {
        case .unauthorized:
            "eeper did not accept this token. Create a new one in eeper: Settings, TV access."
        case let .unreachable(detail):
            "Can't reach eeper. Check that Tailscale is connected on \(device). (\(detail))"
        case let .server(code):
            "eeper returned an error (\(code)). Try again in a moment."
        case .badResponse:
            "eeper sent a response this app does not understand. Update the app."
        }
    }
}

/// The eeper API, signed in with an API token and pinned to the install's own CA.
public final class EeperClient: @unchecked Sendable {
    public let baseURL: URL
    private let token: String
    private let session: URLSession

    /// - Parameters:
    ///   - baseURL: the eeper address, e.g. `https://eeper.example.ts.net`.
    ///   - token: an API token from eeper's Settings, TV access.
    ///   - anchors: eeper's local CA certificate(s). Only certificates chaining to these are trusted.
    public convenience init(baseURL: URL, token: String, anchors: [SecCertificate]) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpCookieStorage = nil
        self.init(
            baseURL: baseURL,
            token: token,
            configuration: configuration,
            delegate: PinnedTrust(anchors: anchors)
        )
    }

    /// For tests: any session configuration (for example one with a stub URLProtocol).
    init(baseURL: URL, token: String, configuration: URLSessionConfiguration, delegate: URLSessionDelegate?) {
        self.baseURL = baseURL
        self.token = token
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    // A URLSession keeps its delegate until it is invalidated, so end it with the client.
    deinit {
        session.finishTasksAndInvalidate()
    }

    /// The server URL for what a person typed: `eeper.example.ts.net`, with or without
    /// `https://` and a trailing slash. Plain `http://` is refused: the token must not travel
    /// unencrypted.
    public static func serverURL(from text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("http://") { return nil }
        if !value.hasPrefix("https://") { value = "https://" + value }
        while value.hasSuffix("/") { value.removeLast() }
        guard let components = URLComponents(string: value),
              let host = components.host, !host.isEmpty,
              components.path.isEmpty, components.query == nil
        else { return nil }
        return components.url
    }

    /// The address to save for a server URL from `serverURL(from:)`: everything after
    /// `https://`, so a port is kept. `serverURL(from:)` reads it back.
    public static func address(of url: URL) -> String {
        String(url.absoluteString.dropFirst("https://".count))
    }

    // MARK: API

    public func cameras() async throws -> [Camera] {
        try Self.decode([Camera].self, from: try await send(path: "api/v1/cameras"))
    }

    public func streamingStatus() async throws -> StreamingStatus {
        try Self.decode(StreamingStatus.self, from: try await send(path: "api/v1/streaming/status"))
    }

    /// "Start anyway": stream for `minutes` even though the crib reads empty.
    public func startAnyway(minutes: Int = 30) async throws -> StreamingStatus {
        let body = try JSONSerialization.data(withJSONObject: ["minutes": minutes])
        let data = try await send(path: "api/v1/streaming/override", method: "POST", body: body)
        return try Self.decode(StreamingStatus.self, from: data)
    }

    /// One GET for the HLS relay. `path` is relative to the server root and `query` is the
    /// raw query string; both were already checked by `ProxyRoute`. Returns any status, so
    /// the relay can pass it on to the player.
    func relay(path: String, query: String?) async throws -> (Data, HTTPURLResponse) {
        guard let url = url(path: path, query: query) else { throw EeperError.badResponse }
        return try await perform(URLRequest(url: url))
    }

    // MARK: plumbing

    private func url(path: String, query: String?) -> URL? {
        var text = baseURL.absoluteString
        if !text.hasSuffix("/") { text += "/" }
        text += path
        if let query, !query.isEmpty { text += "?" + query }
        return URL(string: text)
    }

    private func send(path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        guard let url = url(path: path, query: nil) else { throw EeperError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await perform(request)
        switch response.statusCode {
        case 200 ..< 300: return data
        case 401: throw EeperError.unauthorized
        default: throw EeperError.server(response.statusCode)
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw EeperError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw EeperError.badResponse }
        return (data, http)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseServerDate(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: text))
            }
            return date
        }
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw EeperError.badResponse
        }
    }
}

/// Parses the API's timestamps: ISO 8601 with an offset (`Z` or `+00:00`) and up to six
/// fractional digits, which ISO8601DateFormatter does not accept beyond three.
func parseServerDate(_ text: String) -> Date? {
    var value = text
    if let dot = value.firstIndex(of: ".") {
        let digitsEnd = value[value.index(after: dot)...].firstIndex { !$0.isNumber } ?? value.endIndex
        let digits = value[value.index(after: dot) ..< digitsEnd]
        value.replaceSubrange(dot ..< digitsEnd, with: "." + String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0))
    }
    let withFraction = ISO8601DateFormatter()
    withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = withFraction.date(from: value) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: value)
}
