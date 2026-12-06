// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class MouseWheelColumnActionTests: XCTestCase {
    private let option: CGEventFlags = .maskAlternate
    private let optionControl: CGEventFlags = [.maskAlternate, .maskControl]
    private let optionShift: CGEventFlags = [.maskAlternate, .maskShift]

    private func resolveSlots(
        _ modifiers: CGEventFlags,
        deltaX: CGFloat = 0,
        deltaY: CGFloat = 0,
        slots: MouseWheelAction.Modifiers,
        scroll: CGEventFlags? = nil,
        invert: Bool = false
    ) -> MouseWheelAction? {
        MouseWheelAction.resolve(
            modifiers: modifiers, deltaX: deltaX, deltaY: deltaY, slots: slots, scrollModifier: scroll, invert: invert
        )
    }

    func testHorizontalTicksFocusAndMoveColumnsThroughTheirOwnModifiers() {
        let slots = MouseWheelAction.Modifiers(focusColumn: option, moveColumn: optionControl)
        XCTAssertEqual(resolveSlots(option, deltaX: 1, slots: slots), .focusColumn(next: true))
        XCTAssertEqual(resolveSlots(option, deltaX: -1, slots: slots), .focusColumn(next: false))
        XCTAssertEqual(resolveSlots(optionControl, deltaX: 1, slots: slots), .moveColumn(next: true))
        XCTAssertEqual(resolveSlots(optionControl, deltaX: -1, slots: slots), .moveColumn(next: false))
        XCTAssertEqual(MouseWheelAction.focusColumn(next: true).command, .focus(.right))
        XCTAssertEqual(MouseWheelAction.focusColumn(next: false).command, .focus(.left))
        XCTAssertEqual(MouseWheelAction.moveColumn(next: true).command, .moveColumn(.right))
        XCTAssertEqual(MouseWheelAction.moveColumn(next: false).command, .moveColumn(.left))
    }

    func testColumnSlotsIgnoreVerticalTicksAndWorkspaceSlotsIgnoreHorizontalOnes() {
        let columnOnly = MouseWheelAction.Modifiers(focusColumn: option)
        XCTAssertNil(resolveSlots(option, deltaY: -1, slots: columnOnly))
        let workspaceOnly = MouseWheelAction.Modifiers(workspace: option)
        XCTAssertNil(resolveSlots(option, deltaX: 1, slots: workspaceOnly))
    }

    func testOneModifierServesAVerticalAndAHorizontalSlot() {
        let slots = MouseWheelAction.Modifiers(workspace: option, focusColumn: option)
        XCTAssertEqual(resolveSlots(option, deltaY: -1, slots: slots), .focusWorkspace(next: true))
        XCTAssertEqual(resolveSlots(option, deltaX: 1, slots: slots), .focusColumn(next: true))
    }

    func testInvertFlipsEveryWheelAction() {
        let slots = MouseWheelAction.Modifiers(
            workspace: option, moveColumnToWorkspace: optionControl, focusColumn: option, moveColumn: optionControl
        )
        XCTAssertEqual(resolveSlots(option, deltaY: -1, slots: slots, invert: true), .focusWorkspace(next: false))
        XCTAssertEqual(
            resolveSlots(optionControl, deltaY: 1, slots: slots, invert: true), .moveColumnToWorkspace(next: true)
        )
        XCTAssertEqual(resolveSlots(option, deltaX: 1, slots: slots, invert: true), .focusColumn(next: false))
        XCTAssertEqual(resolveSlots(optionControl, deltaX: -1, slots: slots, invert: true), .moveColumn(next: true))
    }

    func testScrollModifierKeepsPriorityOverColumnSlotsAndDefaultsResolveNothing() {
        let slots = MouseWheelAction.Modifiers(focusColumn: optionShift)
        XCTAssertNil(resolveSlots(optionShift, deltaX: 1, slots: slots, scroll: optionShift))
        XCTAssertEqual(resolveSlots(optionShift, deltaX: 1, slots: slots), .focusColumn(next: true))
        let off = MouseWheelAction.Modifiers()
        XCTAssertNil(resolveSlots(option, deltaX: 1, deltaY: 1, slots: off))
        XCTAssertNil(resolveSlots([], deltaX: 1, deltaY: 1, slots: off))
        XCTAssertTrue(off.activeFlags.isEmpty)
    }

    func testHorizontalDeltaIgnoresATickThatAlsoMovesTheVerticalAxis() {
        XCTAssertEqual(MouseEventHandler.wheelHorizontalDelta(deltaX: 3, deltaY: 0), 3)
        XCTAssertEqual(MouseEventHandler.wheelHorizontalDelta(deltaX: 3, deltaY: -2), 0)
    }

    func testHandlerResolvesColumnActionsFromTheGestureSettings() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        let handler = controller.mouseEventHandler
        XCTAssertNil(handler.resolvedWheelAction(modifiers: option, deltaX: 1, deltaY: 0))
        XCTAssertTrue(handler.wheelActionModifierFlags().isEmpty)

        controller.settings.gestures.wheelColumnModifier = .option
        controller.settings.gestures.wheelColumnMoveModifier = .controlOption
        XCTAssertEqual(handler.wheelActionModifierFlags().count, 2)
        XCTAssertEqual(handler.resolvedWheelAction(modifiers: option, deltaX: 1, deltaY: 0), .focusColumn(next: true))
        XCTAssertEqual(
            handler.resolvedWheelAction(modifiers: optionControl, deltaX: -1, deltaY: 0), .moveColumn(next: false)
        )
        controller.settings.gestures.wheelInvertDirection = true
        XCTAssertEqual(handler.resolvedWheelAction(modifiers: option, deltaX: 1, deltaY: 0), .focusColumn(next: false))
        withExtendedLifetime(controller) {}
    }

    func testShiftedVerticalTickReachesWorkspaceSlotBeforeColumnSlot() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        let handler = controller.mouseEventHandler
        let shift: CGEventFlags = .maskShift

        // macOS sends Shift plus a vertical tick as a horizontal delta. A shared modifier gives the workspace slot.
        controller.settings.gestures.wheelWorkspaceModifier = .shift
        controller.settings.gestures.wheelColumnModifier = .shift
        XCTAssertEqual(
            handler.resolvedWheelAction(modifiers: shift, deltaX: -1, deltaY: 0), .focusWorkspace(next: true)
        )

        // A Shift column slot alone takes the shifted tick as a horizontal tick.
        controller.settings.gestures.wheelWorkspaceModifier = .off
        XCTAssertEqual(handler.resolvedWheelAction(modifiers: shift, deltaX: 1, deltaY: 0), .focusColumn(next: true))

        // Without Shift held, a horizontal tick never reaches a vertical slot.
        controller.settings.gestures.wheelColumnModifier = .off
        controller.settings.gestures.wheelWorkspaceModifier = .option
        XCTAssertNil(handler.resolvedWheelAction(modifiers: option, deltaX: 1, deltaY: 0))
        withExtendedLifetime(controller) {}
    }

    func testHandlerRunsTheWorkspaceCommandOncePerCooldown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        defer { controller.deadlineWheel.stop() }
        controller.settings.gestures.wheelWorkspaceModifier = .option
        controller.settings.gestures.wheelActionCooldownMs = 150
        let monitor = Monitor(
            id: .init(displayId: 1),
            displayId: 1,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            hasNotch: false,
            name: "Wheel Test"
        )
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        for name in 1 ... 3 {
            _ = try XCTUnwrap(manager.workspaceId(for: String(name), createIfMissing: true))
        }
        let workspaces = manager.workspaces(on: monitor.id).map(\.id)
        XCTAssertGreaterThanOrEqual(workspaces.count, 3)
        XCTAssertTrue(manager.setActiveWorkspace(workspaces[0], on: monitor.id))
        func activeIndex() -> Int? {
            manager.activeWorkspaceOrFirst(on: monitor.id).flatMap { workspaces.firstIndex(of: $0.id) }
        }

        let handler = controller.mouseEventHandler
        let clock = WheelColumnTestClock(100)
        handler.wheelActionClock = { clock.now }
        func tick(deltaY: CGFloat) {
            handler.handleScrollWheelFromTap(MouseScrollIntake(
                location: CGPoint(x: 10, y: 10), deltaX: 0, deltaY: deltaY, momentumPhase: 0, phase: 0,
                modifiersRawValue: CGEventFlags.maskAlternate.rawValue
            ))
        }

        tick(deltaY: -1)
        XCTAssertEqual(activeIndex(), 1, "a tick turned toward the user goes to the next workspace")
        clock.now = 100.05
        tick(deltaY: -1)
        XCTAssertEqual(activeIndex(), 1, "a tick inside the cooldown does not run the command")
        clock.now = 100.2
        tick(deltaY: 1)
        XCTAssertEqual(activeIndex(), 0, "a tick away from the user goes to the previous workspace")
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

@MainActor
private final class WheelColumnTestClock {
    var now: TimeInterval

    init(_ now: TimeInterval) {
        self.now = now
    }
}
