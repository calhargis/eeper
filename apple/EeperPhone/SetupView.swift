// SPDX-License-Identifier: AGPL-3.0-only

import EeperKit
import EeperUI
import SwiftUI

/// Sign-in: the eeper address and a token from eeper's Settings, TV access.
struct SetupView: View {
    @EnvironmentObject private var model: AppModel
    @State private var host = ""
    @State private var token = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("eeper").font(.largeTitle.bold())
                // The names are the web app's: the card is "TV access", the button is
                // "Create sign-in token" (web/src/lib/TvAccess.svelte).
                Text("Sign in with a token. In eeper in your browser, open Settings, TV access, and press Create sign-in token. Copy the token and paste it here.")
                    .foregroundStyle(Theme.textMuted)

                TextField("eeper address", text: $host, prompt: Text("eeper.example.ts.net"))
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .field()
                HStack(spacing: 12) {
                    SecureField("Token", text: $token)
                        .submitLabel(.go)
                        .onSubmit(signIn)
                    // The system's paste button reads the clipboard without the "Allow Paste" question.
                    PasteButton(payloadType: String.self) { strings in
                        token = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? token
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                }
                .field()

                if let message = model.message {
                    Text(message).foregroundStyle(Theme.danger)
                }

                Button(action: signIn) {
                    Text(model.busy ? "Signing in…" : "Sign in")
                        .bold()
                        .foregroundStyle(Theme.accentInk)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.busy)

                Text("A token can watch, listen and use Start anyway, but cannot change settings. \(deviceName.capitalizedFirst) also needs Tailscale, signed in to the same tailnet as eeper.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)

                SafetyFooter().padding(.top, 16)
            }
            .frame(maxWidth: 520)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { host = model.savedHost }
    }

    private func signIn() {
        Task { await model.signIn(host: host, token: token) }
    }
}

private extension View {
    /// A text field on the eeper surface color.
    func field() -> some View {
        padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
    }
}

private extension String {
    /// "this iPhone" at the start of a sentence: "This iPhone".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
