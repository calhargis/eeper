// SPDX-License-Identifier: MIT

import SwiftUI

/// A small label with a colored dot: what the stream is doing, and which camera it is.
public struct StatusBadge: View {
    public enum Tone {
        /// Working: the picture is live.
        case ok
        /// Not working yet, or not working now: connecting, reconnecting.
        case warn
        /// Not trying: paused, stopped.
        case idle
    }

    private let label: String
    private let tone: Tone
    private let detail: String

    /// - Parameters:
    ///   - label: the state, for example "LIVE". The caller decides when it is true.
    ///   - detail: the camera name, or empty.
    public init(_ label: String, tone: Tone, detail: String = "") {
        self.label = label
        self.tone = tone
        self.detail = detail
    }

    public var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(label).foregroundStyle(Theme.text)
            if !detail.isEmpty { Text(detail).foregroundStyle(Theme.textMuted).lineLimit(1) }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.border))
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch tone {
        case .ok: Theme.ok
        case .warn: Theme.warn
        case .idle: Theme.textMuted
        }
    }
}
