// SPDX-License-Identifier: MIT

import SwiftUI

/// A message that fills the space where the picture would be, with its actions below.
public struct NoticeView<Actions: View>: View {
    private let title: String
    private let detail: String
    private let actions: Actions

    public init(title: String, detail: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.detail = detail
        self.actions = actions()
    }

    public var body: some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(Theme.text)
            Text(detail)
                .font(.callout)
                .foregroundStyle(Theme.textMuted)
            actions
                .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 520)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
