// FineTuneTests/InteractionWindowTests.swift
//
// Window-level behaviour that matters over a full-screen Space. No window is ever shown on screen.

import AppKit
import SwiftUI
import Testing
@testable import FineTune

extension WindowInteractionSuites {
    @MainActor
    @Suite("Interaction: window behaviour", .serialized)
    struct InteractionWindowTests {

        private func makeSettingsLikeWindow() -> (NSWindow, NSHostingView<AnyView>) {
            let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 300, height: 200),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(Color.clear.background(SettingsWindowSpaceBridge())))
            window.contentView = host
            return (window, host)
        }

        @Test("Settings window: opens on the active Space and may share a full-screen Space")
        func settingsCollectionBehavior() async throws {
            let (window, _) = makeSettingsLikeWindow()
            defer { window.close() }
            // SwiftUI's default for a Settings window carries neither flag.
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(200))
            #expect(window.collectionBehavior.contains(.moveToActiveSpace), "Settings window must move to the active Space")
            #expect(window.collectionBehavior.contains(.fullScreenAuxiliary), "Settings window must be allowed on a full-screen Space")
            #expect(!window.collectionBehavior.contains(.canJoinAllSpaces), ".canJoinAllSpaces conflicts with .moveToActiveSpace")
        }

        @Test("Settings window: floats while key and returns to normal when it resigns key")
        func settingsLevelFollowsKey() async throws {
            let (window, _) = makeSettingsLikeWindow()
            defer { window.close() }
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(200))
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.level == .floating, "key Settings window should float above the full-screen app's window")
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.level == .normal, "Settings window should drop to the normal level when it resigns key")
        }

        @Test("Settings window: SwiftUI re-presenting the scene (collectionBehavior reset) is repaired on becoming key")
        func settingsBehaviorRepaired() async throws {
            let (window, _) = makeSettingsLikeWindow()
            defer { window.close() }
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(200))
            window.collectionBehavior = [.managed]
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.collectionBehavior.contains(.moveToActiveSpace))
            #expect(window.collectionBehavior.contains(.fullScreenAuxiliary))
        }

        @Test("Settings root view installs the Space bridge on its window")
        func settingsRootInstallsBridge() async throws {
            let world = SnapshotWorld(appearance: .dark)
            defer { world.cleanUp() }
            let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 720, height: 560),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = NSHostingView(rootView: SettingsRootView(
                settings: world.settings, audioEngine: world.engine, deviceVolumeMonitor: world.volumeMonitor,
                accessibility: world.accessibility, mediaKeyStatus: world.mediaKeyStatus,
                mediaKeyMonitor: world.mediaKeyMonitor, shortcutsRegistry: world.shortcutsRegistry,
                updateManager: world.updateManager))
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(600))
            #expect(window.collectionBehavior.contains(.moveToActiveSpace), "SettingsRootView does not apply .moveToActiveSpace to its window")
            #expect(window.collectionBehavior.contains(.fullScreenAuxiliary), "SettingsRootView does not apply .fullScreenAuxiliary to its window")
        }
    }
}
