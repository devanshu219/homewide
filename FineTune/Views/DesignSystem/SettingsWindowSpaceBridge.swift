// FineTune/Views/DesignSystem/SettingsWindowSpaceBridge.swift
import SwiftUI
import AppKit

/// Makes the host `NSWindow` (the SwiftUI `Settings` window) open on the ACTIVE Space, including
/// over a full-screen app, and in front.
///
/// Why this exists: FineTune is an `LSUIElement` agent. The popup is a `FluidMenuBarExtra` panel that already carries
/// `.moveToActiveSpace` and `.fullScreenAuxiliary`, but the Settings window is an ordinary SwiftUI window with the
/// default collection behaviour. Opening it from the gear while another app is full screen makes macOS jump to the
/// Space the Settings window was last on (or to the desktop) instead of showing it where the user is, and the
/// window can open behind the full-screen app. The popup then appears to "close and do nothing".
///
/// The bridge:
/// - adds `.moveToActiveSpace` (ordering the window front moves it to the Space the user is looking at) and
///   `.fullScreenAuxiliary` (the window may share a full-screen Space) and removes `.canJoinAllSpaces`, which is
///   mutually exclusive with `.moveToActiveSpace`;
/// - raises the window to `.floating` while it is key so it stays above the full-screen app's window, and drops it
///   back to `.normal` when it resigns key, so after the user returns to their work it behaves like any window.
struct SettingsWindowSpaceBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> SettingsWindowSpaceTrackerView {
        SettingsWindowSpaceTrackerView()
    }

    func updateNSView(_ nsView: SettingsWindowSpaceTrackerView, context: Context) {}
}

final class SettingsWindowSpaceTrackerView: NSView {
    private var observers: [NSObjectProtocol] = []

    /// Level used while the window is key. Above normal windows (including a full-screen app's window), below the popup.
    static let activeLevel: NSWindow.Level = .floating

    /// Applies the Space behaviour. Separate and static so tests can call it on any window.
    static func configure(_ window: NSWindow) {
        var behavior = window.collectionBehavior
        behavior.remove(.canJoinAllSpaces)
        behavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        window.collectionBehavior = behavior
        window.hidesOnDeactivate = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeObservers()
        guard let window else { return }
        Self.configure(window)
        if window.isKeyWindow { window.level = Self.activeLevel }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak window] _ in
            MainActor.assumeIsolated {
                guard let w = window else { return }
                Self.configure(w)   // SwiftUI can rewrite collectionBehavior when it re-presents the scene
                w.level = Self.activeLevel
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak window] _ in
            MainActor.assumeIsolated {
                window?.level = .normal
            }
        })
    }

    private func removeObservers() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }

    deinit { removeObservers() }
}
