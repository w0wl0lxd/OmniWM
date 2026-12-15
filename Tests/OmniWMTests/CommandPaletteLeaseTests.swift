// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class CommandPaletteLeaseTests: XCTestCase {
    func testPalettePausesFocusFollowsMouseIndependentlyOfStatusPanel() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMCommandPaletteLeaseTests-\(UUID().uuidString)", isDirectory: true)
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        let controller = WMController(
            settings: settings,
            clipboardHistoryDirectory: root.appendingPathComponent("clipboard", isDirectory: true),
            diagnosticsDirectory: root.appendingPathComponent("diagnostics", isDirectory: true),
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        let registry = OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
        var environment = CommandPaletteEnvironment()
        environment.frontmostApplication = { nil }
        environment.runningApplication = { _ in nil }
        let palette = CommandPaletteController(
            motionPolicy: MotionPolicy(animationsEnabled: false),
            environment: environment,
            ownedWindowRegistry: registry
        )
        controller.focusPolicyEngine.screenshotSelectionActiveProvider = { false }
        controller.focusPolicyEngine.beginLease(owner: .statusPanel, reason: "status_panel", duration: nil)
        defer {
            if palette.isVisible {
                palette.toggle(wmController: controller)
            }
            if let panel = NSApp.windows.first(where: { $0.delegate === palette }) as? NSPanel {
                registry.unregister(panel)
                panel.close()
                panel.contentView = nil
                panel.delegate = nil
            }
            controller.focusPolicyEngine.endLease(owner: .statusPanel)
            try? FileManager.default.removeItem(at: root)
        }

        palette.show(wmController: controller)
        XCTAssertTrue(palette.isVisible)
        XCTAssertFalse(controller.focusPolicyEngine.evaluate(.focusFollowsMouse).allowsFocusChange)

        controller.focusPolicyEngine.endLease(owner: .statusPanel)
        XCTAssertEqual(controller.focusPolicyEngine.activeLease?.owner, .commandPalette)
        XCTAssertFalse(controller.focusPolicyEngine.evaluate(.focusFollowsMouse).allowsFocusChange)

        palette.toggle(wmController: controller)
        XCTAssertTrue(controller.focusPolicyEngine.evaluate(.focusFollowsMouse).allowsFocusChange)
    }

    func testHandlesLocalKeyReturnsFalseWhileConfirmingClipboardClear() throws {
        let palette = CommandPaletteController(motionPolicy: MotionPolicy(animationsEnabled: false))
        defer { palette.shutdown() }
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ))

        XCTAssertTrue(palette.handlesLocalKey(event))
        palette.isConfirmingClipboardClear = true
        XCTAssertFalse(palette.handlesLocalKey(event))
        palette.isConfirmingClipboardClear = false
        XCTAssertTrue(palette.handlesLocalKey(event))
    }

    func testShutdownUnregistersCommandPalettePanelFromOwnedWindowRegistry() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMCommandPaletteShutdownTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        let registry = OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
        let controller = WMController(
            settings: settings,
            clipboardHistoryDirectory: root.appendingPathComponent("clipboard", isDirectory: true),
            diagnosticsDirectory: root.appendingPathComponent("diagnostics", isDirectory: true),
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            ),
            ownedWindowRegistry: registry
        )
        controller.commandPaletteController.show(wmController: controller)
        let panel = try XCTUnwrap(controller.commandPaletteController.presentation.panel)
        XCTAssertTrue(registry.contains(window: panel))

        controller.cleanupUIOnStop()

        XCTAssertFalse(controller.commandPaletteController.isVisible)
        XCTAssertNil(controller.commandPaletteController.presentation.panel)
        XCTAssertFalse(registry.contains(window: panel))
    }
}
