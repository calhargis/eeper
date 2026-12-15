// SPDX-License-Identifier: AGPL-3.0-only

import EeperKit
import EeperUI
import SwiftUI

/// The account sheet: which eeper this is, sign out, and the app version.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        LabeledContent("eeper address", value: model.savedHost)
                        LabeledContent("Version", value: version)
                    }
                    Section {
                        Button("Sign out", role: .destructive) {
                            dismiss()
                            model.signOut()
                        }
                    } footer: {
                        Text("Sign out forgets the token on \(deviceName). To end its access, revoke the token in eeper: Settings, TV access.")
                    }
                }
                .listRowBackground(Theme.surface)
                Section {
                    SafetyFooter().listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("eeper")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(short) (\(build))"
    }
}
