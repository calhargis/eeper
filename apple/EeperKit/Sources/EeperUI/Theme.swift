// SPDX-License-Identifier: MIT

import SwiftUI

/// The eeper colors: the web app's dark palette (web/src/app.css, `:root`). The apps are
/// dark only, like a monitor at night. A test compares these values with the CSS.
public enum Theme {
    public static let background = Color(hex: 0x14110F)
    public static let surface = Color(hex: 0x201B18)
    public static let text = Color(hex: 0xF2ECE3)
    public static let accent = Color(hex: 0x6FD6C4)
    /// Text on an accent fill.
    public static let accentInk = Color(hex: 0x08130F)
    public static let warn = Color(hex: 0xF0B24A)
    public static let danger = Color(hex: 0xF28B7A)
    public static let ok = Color(hex: 0x7DD6A4)
    /// The CSS mixes this one: 52% text, 48% background.
    public static let textMuted = Color(hex: 0x878380)
    /// The CSS mixes this one: 84% surface, 16% text.
    public static let border = Color(hex: 0x423C38)

    /// The hex values, for the test that compares them with the web app's CSS.
    static let palette: [String: UInt32] = [
        "bg": 0x14110F, "surface": 0x201B18, "text": 0xF2ECE3, "accent": 0x6FD6C4,
        "accent-ink": 0x08130F, "warn": 0xF0B24A, "danger": 0xF28B7A, "ok": 0x7DD6A4,
    ]
}

extension Color {
    /// An sRGB color from 0xRRGGBB.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
