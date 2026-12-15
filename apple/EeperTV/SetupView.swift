// SPDX-License-Identifier: AGPL-3.0-only

import EeperKit
import SwiftUI

/// Sign-in: the eeper address and a token from eeper's Settings, TV access.
struct SetupView: View {
    @EnvironmentObject private var model: AppModel
    @State private var host = ""
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 36) {
            Text("eeper").font(.largeTitle).bold()
            Text("Sign in with a token. In eeper on your phone or computer, open Settings, TV access, and create one. When the TV asks for the token, your iPhone shows a keyboard you can paste into.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: 1300, alignment: .leading)

            TextField("eeper address, for example eeper.example.ts.net", text: $host)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Token", text: $token)

            if let message = model.message {
                Text(message).foregroundStyle(.red)
            }

            Button(model.busy ? "Signing in…" : "Sign in") {
                Task { await model.signIn(host: host, token: token) }
            }
            .disabled(model.busy)

            Text("This Apple TV also needs Tailscale, signed in to the same tailnet as eeper.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 1400)
        .padding(80)
        .onAppear { host = model.savedHost }
    }
}
