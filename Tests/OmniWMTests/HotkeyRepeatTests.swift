// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class HotkeyRepeatTests: XCTestCase {
    func testRepeatAllowlistCoversNavigationMovementResizeAndWorkspaceStepping() {
        let allowed: [HotkeyCommand] = [
            .focus(.left),
            .focus(.down),
            .move(.right),
            .moveColumn(.left),
            .windowMovement(.down),
            .windowMovement(.upOrToWorkspaceUp),
            .focusNavigation(.downOrLeft),
            .focusNavigation(.upOrRight),
            .focusNavigation(.windowOrWorkspaceDown),
            .sizing(.resizeContainerPrimarySpan(grow: true)),
            .sizing(.resizeWindowSecondarySpan(grow: false)),
            .dwindle(.resizeFocusedWindow(true)),
            .workspace(.next),
            .workspace(.previous),
            .workspace(.moveUp),
            .column(.moveToWorkspaceDown),
            .windowMovement(.consumeOrExpelLeft),
            .windowMovement(.consumeOrExpelRight)
        ]
        for command in allowed {
            XCTAssertTrue(command.acceptsKeyRepeat, "\(command)")
        }
    }

    func testRepeatIsDroppedForToggleCloseAndJumpCommands() {
        let dropped: [HotkeyCommand] = [
            .windowState(.close),
            .windowState(.toggleFloating),
            .fullscreen(.managed),
            .fullscreen(.native),
            .openCommandPalette,
            .presentation(.overview),
            .monitorFocus(.next),
            .workspace(.toggleLayout),
            .workspace(.backAndForth),
            .workspace(.switchTo(2)),
            .column(.toggleTabbed),
            .sizing(.cycleSizeForward),
            .sizing(.undo),
            .focusNavigation(.previous),
            .focusNavigation(.columnFirst),
            .raiseAllFloatingWindows,
            .toggleFloatingFocus,
            .scratchpad(.toggle(0)),
            .openApp("com.apple.finder")
        ]
        for command in dropped {
            XCTAssertFalse(command.acceptsKeyRepeat, "\(command)")
        }
    }

    func testHeldChordIsIgnoredForAOneShotCommand() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        let handler = controller.commandHandler
        let press = PhysicalHotkeyTrigger(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(optionKey), isRepeat: false)
        let held = PhysicalHotkeyTrigger(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(optionKey), isRepeat: true)
        let missingApp = HotkeyCommand.openApp("org.omniwm.tests.absent.\(UUID().uuidString)")

        XCTAssertEqual(handler.handleHotkeyInvocation(HotkeyInvocation(command: missingApp, trigger: press)), .notFound)
        XCTAssertEqual(
            handler.handleHotkeyInvocation(HotkeyInvocation(command: missingApp, trigger: held)),
            .executed,
            "a held chord must not reach a one-shot command"
        )
        withExtendedLifetime(controller) {}
    }

    private func makeController(_ root: URL) -> WMController {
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
        return WMController(
            settings: settings,
            clipboardHistoryDirectory: root.appendingPathComponent("clipboard"),
            diagnosticsDirectory: root.appendingPathComponent("diagnostics"),
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
    }
}
