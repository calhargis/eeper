// SPDX-License-Identifier: MIT

import SwiftUI

/// The safety wording, word for word from the web app. eeper is a sleep-insight tool: copy
/// in the apps must not read as a medical, diagnostic or alarm claim.
public enum SafetyCopy {
    /// The footer of every web page (web/src/routes/+layout.svelte).
    public static let footer = "Not a medical device — a sleep-insight and awareness tool only."
    /// The note under the web app's room sound (web/src/lib/AudioMonitor.svelte).
    public static let sound = "The room's sound, live from the microphone — for awareness, not a medical or diagnostic signal."
}

/// The "Not a medical device" line at the bottom of a screen.
public struct SafetyFooter: View {
    public init() {}

    public var body: some View {
        Text(SafetyCopy.footer)
            .font(.caption)
            .foregroundStyle(Theme.textMuted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}
