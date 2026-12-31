// FineTune/Views/Menu/MenuGlass.swift
import AppKit
import SwiftUI

/// Colours of the menu. Text and controls sit on see-through glass, so these are stronger than the system's own
/// secondary styles, which fade over a bright or busy wallpaper.
enum MenuStyle {
    static let secondaryText = DesignTokens.dynamicColor(
        name: "menuSecondaryText", light: NSColor.black.withAlphaComponent(0.70), dark: NSColor.white.withAlphaComponent(0.74))
    static let group = DesignTokens.dynamicColor(
        name: "menuGroup", light: NSColor.white.withAlphaComponent(0.55), dark: NSColor.white.withAlphaComponent(0.08))
    /// Keeps the glass from taking on so much of the wallpaper that text gets hard to read.
    static let wash = DesignTokens.dynamicColor(
        name: "menuWash", light: NSColor.white.withAlphaComponent(0.62), dark: NSColor.black.withAlphaComponent(0.52))
    static let controlFill = DesignTokens.dynamicColor(
        name: "menuControlFill", light: NSColor.black.withAlphaComponent(0.08), dark: NSColor.white.withAlphaComponent(0.13))
    static let hover = DesignTokens.dynamicColor(
        name: "menuHover", light: NSColor.black.withAlphaComponent(0.07), dark: NSColor.white.withAlphaComponent(0.10))
    static let badge = DesignTokens.dynamicColor(
        name: "menuBadge", light: NSColor.black.withAlphaComponent(0.12), dark: NSColor.white.withAlphaComponent(0.18))

    static let groupRadius: CGFloat = 12
    static let rowPadding: CGFloat = 10
    /// Smallest clickable size.
    static let target: CGFloat = 28
    static let iconColumn: CGFloat = 28
}

/// Gives the menu window the glass of macOS 26 and later. Before that it keeps the blur it was made with.
struct MenuGlassInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { InstallerView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class InstallerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Not now: AppKit is still moving this very view.
            DispatchQueue.main.async { [weak self] in self?.install() }
        }

        private func install() {
            guard #available(macOS 26.0, *), let window,
                  String(describing: type(of: window)).contains("FluidMenuBarExtra"),
                  let blur = window.contentView as? NSVisualEffectView,
                  let host = blur.subviews.first(where: { isDescendant(of: $0) }) else { return }
            let glass = NSGlassEffectView(frame: blur.frame)
            glass.cornerRadius = 18
            host.removeFromSuperview()
            glass.contentView = host
            window.backgroundColor = .clear
            window.contentView = glass
        }
    }
}

extension View {
    /// A plain filled group. The window is the only glass, so nothing stacks glass on glass.
    func menuGroup() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(MenuStyle.group, in: RoundedRectangle(cornerRadius: MenuStyle.groupRadius, style: .continuous))
    }
}

/// An icon button with a full-size click area.
struct MenuIconButtonStyle: ButtonStyle {
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .frame(width: MenuStyle.target, height: MenuStyle.target)
            .background(isHovered && isEnabled ? MenuStyle.hover : .clear, in: Circle())
            .contentShape(Circle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .onHover { isHovered = $0 }
    }
}

/// A line of the menu's lower part, like an item of a macOS menu.
struct MenuCommandRow: View {
    let title: String
    let symbol: String
    let shortcut: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer()
                Text(shortcut).foregroundStyle(MenuStyle.secondaryText)
            }
            .padding(.horizontal, MenuStyle.rowPadding)
            .frame(height: MenuStyle.target)
            .background(isHovered ? MenuStyle.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
    }
}
