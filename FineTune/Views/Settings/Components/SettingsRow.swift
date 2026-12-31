// FineTune/Views/Settings/Components/SettingsRow.swift
import SwiftUI

/// One Form row: title (+ optional secondary description) on the leading
/// side, the control on the trailing side. Padding and minimum height come
/// from the grouped `Form`.
@MainActor
struct SettingsRow<Trailing: View>: View {
    private let title: String
    private let description: String?
    @ViewBuilder private let trailing: () -> Trailing

    init(
        _ title: String,
        description: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.description = description
        self.trailing = trailing
    }

    var body: some View {
        LabeledContent {
            trailing()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let description {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Kept so call sites compile. The grouped `Form` draws its own separators.
struct SettingsRowDivider: View {
    var body: some View {
        EmptyView()
    }
}
