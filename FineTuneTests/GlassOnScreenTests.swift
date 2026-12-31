// FineTuneTests/GlassOnScreenTests.swift
import AppKit
import SwiftUI
import Testing
@testable import FineTune

/// Shows the real menu on the real screen over backdrops, because glass is drawn by macOS and not by an off-screen
/// picture. Off unless FT_GLASS_SECONDS is set; a script takes the screenshot meanwhile.
/// Its name makes the menu treat it as its own window.
private final class FluidMenuBarExtraProbeWindow: NSPanel {}

extension WindowInteractionSuites {
    @MainActor
    @Suite("Glass on screen", .serialized)
    struct GlassOnScreenTests {
        @Test("menu over bright, dark and busy backdrops")
        func glass() async throws {
            let environment = ProcessInfo.processInfo.environment
            guard let seconds = environment["FT_GLASS_SECONDS"].flatMap(Double.init) else { return }
            let options = environment["FT_GLASS_OPTIONS"] != nil
            let screen = try #require(NSScreen.main).visibleFrame
            var windows: [NSWindow] = [], worlds: [SnapshotWorld] = []
            let backdrops: [AnyView] = [
                AnyView(Color.white), AnyView(Color.black),
                AnyView(Canvas { context, size in
                    for x in stride(from: 0, to: size.width, by: 26) {
                        for y in stride(from: 0, to: size.height, by: 26) {
                            context.fill(Path(CGRect(x: x, y: y, width: 26, height: 26)),
                                         with: .color(Color(hue: (x * 7 + y * 3).truncatingRemainder(dividingBy: 360) / 360, saturation: 0.9, brightness: (Int(x + y) / 26) % 2 == 0 ? 1 : 0.35)))
                        }
                    }
                }),
            ]
            let column = min(400, screen.width / 3)
            for (index, backdrop) in backdrops.enumerated() {
                let dark = environment["FT_GLASS_DARK"] != nil
                let world = SnapshotWorld(appearance: dark ? .dark : .light)
                worlds.append(world)
                world.installStandardDevices()
                world.installStandardApps()
                world.playOnHomePodAndMac()
                let frame = NSRect(x: screen.minX + CGFloat(index) * column, y: screen.minY, width: column, height: screen.height)
                let back = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
                back.isReleasedWhenClosed = false
                back.level = .statusBar
                back.contentView = NSHostingView(rootView: backdrop)
                back.orderFrontRegardless()

                let host = NSHostingView(rootView: AnyView(world.makePopup().ignoresSafeArea().fixedSize()))
                host.translatesAutoresizingMaskIntoConstraints = false
                let size = host.fittingSize
                host.sizingOptions = []
                let menu = FluidMenuBarExtraProbeWindow(
                    contentRect: NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 20, width: size.width, height: size.height),
                    styleMask: [.titled, .nonactivatingPanel, .utilityWindow, .fullSizeContentView], backing: .buffered, defer: false)
                menu.isReleasedWhenClosed = false
                menu.isOpaque = false
                menu.titleVisibility = .hidden
                menu.titlebarAppearsTransparent = true
                for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { menu.standardWindowButton(button)?.isHidden = true }
                menu.hidesOnDeactivate = false
                menu.level = .popUpMenu
                let blur = NSVisualEffectView()
                blur.blendingMode = .behindWindow
                blur.state = .active
                blur.material = .popover
                menu.contentView = blur
                blur.addSubview(host)
                NSLayoutConstraint.activate([
                    host.topAnchor.constraint(equalTo: blur.topAnchor), host.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
                    host.leadingAnchor.constraint(equalTo: blur.leadingAnchor), host.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
                ])
                // The app sizes the window, title bar included, to its content.
                menu.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 20, width: size.width, height: size.height), display: true)
                menu.orderFrontRegardless()
                windows += [back, menu]
                try await Task.sleep(for: .milliseconds(300))
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: menu)
                if #available(macOS 26.0, *) { #expect(menu.contentView is NSGlassEffectView, "the menu did not get its glass") }
                if options { SnapshotDriver.press(any: ["Outputs for"], in: host, exact: false, index: 2) }
            }
            try await Task.sleep(for: .seconds(seconds))
            for window in windows { window.orderOut(nil); window.close() }
            for world in worlds { world.cleanUp() }
        }
    }
}
