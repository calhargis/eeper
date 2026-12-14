// SPDX-License-Identifier: MIT

import Foundation

/// A camera, as `GET /api/v1/cameras` returns it.
public struct Camera: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let enabled: Bool
    public let hasAudio: Bool
    public let online: Bool?

    public init(id: Int, name: String, enabled: Bool, hasAudio: Bool, online: Bool?) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.hasAudio = hasAudio
        self.online = online
    }
}

/// Presence gating, as `GET /api/v1/streaming/status` returns it.
///
/// `streaming` is the answer that matters: whether the camera is live right now. When it is
/// false because the crib reads empty, `reason` is `no_presence` and the app offers
/// "Start anyway".
public struct StreamingStatus: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let available: Bool
    public let streaming: Bool
    public let reason: String
    public let overrideUntil: Date?

    public init(enabled: Bool, available: Bool, streaming: Bool, reason: String, overrideUntil: Date?) {
        self.enabled = enabled
        self.available = available
        self.streaming = streaming
        self.reason = reason
        self.overrideUntil = overrideUntil
    }

    /// The camera is paused because the crib reads empty, and "Start anyway" would help.
    public var pausedForEmptyCrib: Bool { !streaming && reason == "no_presence" }
}
