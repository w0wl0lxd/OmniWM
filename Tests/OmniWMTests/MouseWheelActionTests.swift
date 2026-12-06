// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class MouseWheelActionTests: XCTestCase {
    private let option: CGEventFlags = .maskAlternate
    private let optionControl: CGEventFlags = [.maskAlternate, .maskControl]
    private let optionShift: CGEventFlags = [.maskAlternate, .maskShift]

    private func resolve(
        _ modifiers: CGEventFlags,
        deltaY: CGFloat,
        workspace: CGEventFlags? = nil,
        column: CGEventFlags? = nil,
        scroll: CGEventFlags? = nil
    ) -> MouseWheelAction? {
        MouseWheelAction.resolve(
            modifiers: modifiers,
            deltaY: deltaY,
            workspaceModifier: workspace ?? option,
            columnModifier: column ?? optionControl,
            scrollModifier: scroll
        )
    }

    func testWheelDownAndUpMapToNextAndPreviousWorkspace() {
        XCTAssertEqual(resolve(option, deltaY: -1), .focusWorkspace(next: true))
        XCTAssertEqual(resolve(option, deltaY: 1), .focusWorkspace(next: false))
        XCTAssertEqual(MouseWheelAction.focusWorkspace(next: true).command, .workspace(.next))
        XCTAssertEqual(MouseWheelAction.focusWorkspace(next: false).command, .workspace(.previous))
    }

    func testSecondModifierMovesTheColumnToTheNextOrPreviousWorkspace() {
        XCTAssertEqual(resolve(optionControl, deltaY: -1), .moveColumnToWorkspace(next: true))
        XCTAssertEqual(resolve(optionControl, deltaY: 1), .moveColumnToWorkspace(next: false))
        XCTAssertEqual(MouseWheelAction.moveColumnToWorkspace(next: true).command, .column(.moveToWorkspaceDown))
        XCTAssertEqual(MouseWheelAction.moveColumnToWorkspace(next: false).command, .column(.moveToWorkspaceUp))
    }

    func testUnboundOrExtraModifiersAndEmptyDeltaLeaveTheWheelAlone() {
        XCTAssertNil(resolve([], deltaY: -1))
        XCTAssertNil(resolve(.maskCommand, deltaY: -1))
        XCTAssertNil(resolve([.maskAlternate, .maskCommand], deltaY: -1))
        XCTAssertNil(resolve(option, deltaY: 0))
        XCTAssertNil(resolve(option, deltaY: 0.0001))
    }

    func testOffModifiersNeverMatch() {
        XCTAssertNil(resolve(option, deltaY: -1, workspace: [], column: []))
        XCTAssertNil(resolve([], deltaY: -1, workspace: [], column: []))
    }

    func testScrollModifierKeepsPriorityOverAWheelAction() {
        XCTAssertNil(resolve(optionShift, deltaY: -1, workspace: optionShift, scroll: optionShift))
        XCTAssertEqual(
            resolve(optionShift, deltaY: -1, workspace: optionShift, scroll: nil),
            .focusWorkspace(next: true)
        )
    }

    func testShiftTurnsAVerticalTickIntoAHorizontalOne() {
        XCTAssertEqual(MouseEventHandler.wheelActionDelta(deltaX: 3, deltaY: -2, modifiers: .maskShift), -2)
        XCTAssertEqual(MouseEventHandler.wheelActionDelta(deltaX: 3, deltaY: 0, modifiers: .maskShift), 3)
        XCTAssertEqual(MouseEventHandler.wheelActionDelta(deltaX: 3, deltaY: 0, modifiers: .maskAlternate), 0)
    }

    func testGateAdmitsOneTickPerCooldownWithAFakeClock() {
        var gate = MouseWheelActionGate()
        XCTAssertTrue(gate.admit(at: 10.000, cooldown: 0.15))
        XCTAssertFalse(gate.admit(at: 10.050, cooldown: 0.15))
        XCTAssertFalse(gate.admit(at: 10.149, cooldown: 0.15))
        XCTAssertTrue(gate.admit(at: 10.150, cooldown: 0.15))
        XCTAssertFalse(gate.admit(at: 10.200, cooldown: 0.15))
        XCTAssertTrue(gate.admit(at: 10.400, cooldown: 0.15))
    }

    func testZeroCooldownAdmitsEveryTickAndAClockStepBackResets() {
        var gate = MouseWheelActionGate()
        XCTAssertTrue(gate.admit(at: 5, cooldown: 0))
        XCTAssertTrue(gate.admit(at: 5, cooldown: 0))
        XCTAssertTrue(gate.admit(at: 1, cooldown: 0.15))
    }

    func testHandlerAppliesTheCooldownToDiscreteWheelTicks() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        controller.settings.gestures.wheelWorkspaceModifier = .option
        controller.settings.gestures.wheelActionCooldownMs = 150
        let handler = controller.mouseEventHandler
        let clock = WheelTestClock(100)
        handler.wheelActionClock = { clock.now }
        func setNow(_ value: TimeInterval) {
            clock.now = value
        }

        func tick(deltaY: CGFloat) {
            handler.handleScrollWheelFromTap(MouseScrollIntake(
                location: CGPoint(x: 10, y: 10), deltaX: 0, deltaY: deltaY, momentumPhase: 0, phase: 0,
                modifiersRawValue: CGEventFlags.maskAlternate.rawValue
            ))
        }

        tick(deltaY: -1)
        XCTAssertEqual(handler.wheelActionGate.lastAdmittedAt, 100)
        setNow(100.05)
        tick(deltaY: -1)
        XCTAssertEqual(handler.wheelActionGate.lastAdmittedAt, 100, "a tick inside the cooldown is dropped")
        setNow(100.2)
        tick(deltaY: 1)
        XCTAssertEqual(handler.wheelActionGate.lastAdmittedAt, 100.2)
        withExtendedLifetime(controller) {}
    }

    func testHandlerIgnoresTheWheelWhileTheActionIsOff() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        let handler = controller.mouseEventHandler
        handler.wheelActionClock = { 1 }

        handler.handleScrollWheelFromTap(MouseScrollIntake(
            location: CGPoint(x: 10, y: 10), deltaX: 0, deltaY: -1, momentumPhase: 0, phase: 0,
            modifiersRawValue: CGEventFlags.maskAlternate.rawValue
        ))

        XCTAssertNil(handler.wheelActionGate.lastAdmittedAt)
        withExtendedLifetime(controller) {}
    }

    func testWheelAndDragEdgeSettingsRoundTripAndClamp() throws {
        var export = SettingsExport.defaults()
        XCTAssertEqual(export.gestures.wheelWorkspaceModifier, .off)
        XCTAssertEqual(export.gestures.wheelColumnModifier, .off)
        XCTAssertEqual(export.gestures.wheelColumnMoveModifier, .off)
        XCTAssertEqual(export.gestures.wheelInvertDirection, false)
        XCTAssertEqual(export.gestures.wheelActionCooldownMs, 150)
        XCTAssertEqual(export.gestures.dragEdgeScrollDelayMs, 300)
        XCTAssertNil(export.gestures.dragEdgeZoneWidth)

        export.gestures.wheelWorkspaceModifier = .option
        export.gestures.wheelMoveColumnModifier = .controlOption
        export.gestures.wheelColumnModifier = .option
        export.gestures.wheelColumnMoveModifier = .controlOption
        export.gestures.wheelInvertDirection = true
        export.gestures.wheelActionCooldownMs = 200
        export.gestures.dragEdgeScrollDelayMs = 150
        export.gestures.dragEdgeZoneWidth = 48
        let decoded = try SettingsTOMLCodec.decode(SettingsTOMLCodec.encode(export))
        XCTAssertEqual(decoded.gestures, export.gestures)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let gestures = makeController(root).settings.gestures
        gestures.apply(decoded.gestures)
        XCTAssertEqual(gestures.export(), decoded.gestures)
        gestures.wheelActionCooldownMs = 99_999
        gestures.dragEdgeScrollDelayMs = -5
        gestures.dragEdgeZoneWidth = 1
        XCTAssertEqual(gestures.wheelActionCooldownMs, 2_000)
        XCTAssertEqual(gestures.dragEdgeScrollDelayMs, 0)
        XCTAssertEqual(gestures.dragEdgeZoneWidth, 8)
        gestures.dragEdgeZoneWidth = nil
        XCTAssertNil(gestures.dragEdgeZoneWidth)
    }

    func testDragEdgeSettingsDriveTheHandlerDelayAndZoneWidth() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root)
        let handler = controller.mouseEventHandler
        XCTAssertEqual(handler.liveEdgeScrollDelay, MoveConfiguration.liveEdgeScrollDelay)
        XCTAssertEqual(
            handler.liveEdgeZoneWidth(forSpan: 2_000),
            MoveConfiguration.liveEdgeZoneWidth(forDisplayWidth: 2_000)
        )

        controller.settings.gestures.dragEdgeScrollDelayMs = 750
        controller.settings.gestures.dragEdgeZoneWidth = 64
        XCTAssertEqual(handler.liveEdgeScrollDelay, 0.75, accuracy: 0.0001)
        XCTAssertEqual(handler.liveEdgeZoneWidth(forSpan: 2_000), 64)

        controller.settings.gestures.dragEdgeZoneWidth = nil
        XCTAssertEqual(
            handler.liveEdgeZoneWidth(forSpan: 2_000),
            MoveConfiguration.liveEdgeZoneWidth(forDisplayWidth: 2_000)
        )
    }

    func testFileWithoutTheNewKeysKeepsTheDefaults() throws {
        let defaults = SettingsExport.defaults()
        let source = String(decoding: try SettingsTOMLCodec.encode(defaults), as: UTF8.self)
        let stripped = source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                ![
                    "wheelWorkspaceModifier", "wheelMoveColumnModifier", "wheelColumnModifier",
                    "wheelColumnMoveModifier", "wheelInvertDirection", "wheelActionCooldownMs",
                    "dragEdgeScrollDelayMs"
                ].contains { line.hasPrefix($0) }
            }
            .joined(separator: "\n")
        let decoded = try SettingsTOMLCodec.decode(Data(stripped.utf8))
        let settings = GestureSettings()
        settings.apply(decoded.gestures)
        XCTAssertEqual(settings.wheelWorkspaceModifier, .off)
        XCTAssertEqual(settings.wheelColumnModifier, .off)
        XCTAssertEqual(settings.wheelColumnMoveModifier, .off)
        XCTAssertFalse(settings.wheelInvertDirection)
        XCTAssertEqual(settings.wheelActionCooldownMs, 150)
        XCTAssertEqual(settings.dragEdgeScrollDelayMs, 300)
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
private final class WheelTestClock {
    var now: TimeInterval

    init(_ now: TimeInterval) {
        self.now = now
    }
}
