// FineTune/Views/Settings/Components/SettingsSection.swift
import SwiftUI

/// Native grouped-`Form` section. Must be used inside a `Form` with
/// `.formStyle(.grouped)`; the system supplies the header style, the inset
/// group background and the row separators.
@MainActor
struct SettingsSection<Content: View>: View {
    private let title: String?
    @ViewBuilder private let content: () -> Content

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        Section {
            content()
        } header: {
            if let title {
                Text(title)
            }
        }
    }
}
