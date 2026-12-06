// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class MonitorDirectionalFocusTests: XCTestCase {
    private struct Fixture {
        let controller: WMController
        let monitors: [Monitor]
        let workspaceIds: [WorkspaceDescriptor.ID]
    }

    // Frames use AppKit coordinates, so a larger y is a display above.
    private static let stacked = [
        CGRect(x: 0, y: 0, width: 1600, height: 900),
        CGRect(x: 0, y: 900, width: 1600, height: 900)
    ]
    private static let lShaped = [
        CGRect(x: 0, y: 0, width: 1600, height: 900),
        CGRect(x: 1600, y: 0, width: 1600, height: 900),
        CGRect(x: 0, y: 900, width: 1600, height: 900)
    ]

    func testFocusMonitorUpAndDownFollowStackedDisplays() throws {
        let fixture = try makeFixture(frames: Self.stacked)

        try focus(.up, in: fixture, expecting: 1)
        try focus(.down, in: fixture, expecting: 0)
    }

    func testFocusMonitorIgnoresADirectionWithoutADisplay() throws {
        let fixture = try makeFixture(frames: Self.stacked)

        try focus(.left, in: fixture, expecting: 0)
        try focus(.right, in: fixture, expecting: 0)
        try focus(.down, in: fixture, expecting: 0)
    }

    func testFocusMonitorResolvesLShapedDisplaysByGeometry() throws {
        let fixture = try makeFixture(frames: Self.lShaped)

        try focus(.up, in: fixture, expecting: 2)
        try focus(.down, in: fixture, expecting: 0)
        try focus(.right, in: fixture, expecting: 1)
        try focus(.up, in: fixture, expecting: 1)
        try focus(.left, in: fixture, expecting: 0)
    }

    func testFocusMonitorLandsOnADisplayWithoutWindows() throws {
        let fixture = try makeFixture(frames: Self.stacked)
        let target = fixture.monitors[1]

        try focus(.up, in: fixture, expecting: 1)

        XCTAssertEqual(fixture.controller.workspaceManager.interactionMonitorId, target.id)
        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.workspaceIds[1])
    }

    func testIPCNamesAndActionIDsExistForEveryDirection() throws {
        let expected: [(IPCMonitorFocusCommand, String)] = [
            (.left, "focusMonitor.left"), (.right, "focusMonitor.right"),
            (.up, "focusMonitor.up"), (.down, "focusMonitor.down")
        ]
        for (command, id) in expected {
            let spec = try XCTUnwrap(ActionCatalog.spec(for: .monitorFocus(command)))
            XCTAssertEqual(spec.id, id)
            XCTAssertEqual(spec.defaultBinding, .unassigned)
            XCTAssertEqual(spec.ipcCommandName, .monitorFocus(command))
            XCTAssertEqual(IPCCommandName(rawValue: command.rawValue), .monitorFocus(command))
        }
        XCTAssertEqual(IPCMonitorFocusCommand.up.rawValue, "focus-monitor-up")
        let descriptor = try XCTUnwrap(IPCAutomationManifest.commandDescriptor(for: .monitorFocus(.up)))
        XCTAssertEqual(descriptor.commandWords, ["focus-monitor", "up"])
        XCTAssertTrue(descriptor.arguments.isEmpty)
    }

    func testColumnMoveToMonitorIPCRequestRoundTripsAndMapsToTheNativeAction() throws {
        let request = try IPCCommandRequest(
            name: .column(.moveToMonitor),
            argumentValues: [.direction(.up)]
        )
        XCTAssertEqual(request, .column(.moveToMonitor(direction: .up)))
        guard case let .column(command) = request else { return XCTFail("Expected a column request") }
        XCTAssertEqual(HotkeyCommand(ipc: command), .column(.moveToMonitor(.up)))
        XCTAssertEqual(HotkeyCommand.column(.moveToMonitor(.up)).layoutCompatibility, .niri)

        for (suffix, direction) in [("left", Direction.left), ("right", .right), ("up", .up), ("down", .down)] {
            let spec = try XCTUnwrap(ActionCatalog.spec(for: "moveColumnToMonitor.\(suffix)"))
            XCTAssertEqual(spec.command, .column(.moveToMonitor(direction)))
            XCTAssertEqual(spec.defaultBinding, .unassigned)
            XCTAssertEqual(spec.ipcCommandName, .column(.moveToMonitor))
        }
    }

    private func focus(_ command: IPCMonitorFocusCommand, in fixture: Fixture, expecting index: Int) throws {
        let controller = fixture.controller
        let workspaceId = try XCTUnwrap(controller.activeWorkspace()?.id)
        try LayoutRefreshTestSupport.withBlocked(controller, in: workspaceId, reason: .workspaceTransition) {
            XCTAssertEqual(controller.commandHandler.performCommand(.monitorFocus(command)), .executed)
        }
        XCTAssertEqual(
            controller.workspaceManager.interactionMonitorId,
            fixture.monitors[index].id,
            "focus-monitor \(command.rawValue)"
        )
    }

    private func makeSettings(root: URL, monitors: [Monitor]) -> SettingsStore {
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
        settings.animationsEnabled = false
        settings.workspaces.defaultLayoutType = .niri
        settings.workspaces.configurations = monitors.enumerated().map { index, monitor in
            WorkspaceConfiguration(
                name: String(index + 1),
                monitorAssignment: .specificDisplay(OutputId(from: monitor)),
                layoutType: .niri
            )
        }
        return settings
    }

    private func makeFixture(frames: [CGRect]) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MonitorDirectionalFocusTests-\(UUID().uuidString)", isDirectory: true)
        let monitors = frames.enumerated().map { index, frame in
            Monitor(
                id: .init(displayId: UInt32(489_000 + index)),
                displayId: UInt32(489_000 + index),
                frame: frame,
                visibleFrame: frame,
                hasNotch: false,
                name: "Directional Focus \(index)"
            )
        }
        let settings = makeSettings(root: root, monitors: monitors)
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        controller.workspaceManager.applyMonitorConfigurationChange(monitors)
        controller.workspaceManager.applySettings()
        let niriEngine = NiriLayoutEngine()
        niriEngine.animationClock = controller.animationClock
        controller.niriEngine = niriEngine
        controller.niriLayoutHandler.syncMonitorsToNiriEngine()

        let workspaceIds = try monitors.indices.map { index in
            try XCTUnwrap(controller.workspaceManager.workspaceId(named: String(index + 1)))
        }
        for (monitor, workspaceId) in zip(monitors.dropFirst(), workspaceIds.dropFirst()) {
            XCTAssertTrue(
                controller.workspaceManager.setActiveWorkspace(
                    workspaceId,
                    on: monitor.id,
                    updateInteractionMonitor: false
                )
            )
        }
        XCTAssertTrue(
            controller.workspaceManager.setActiveWorkspace(workspaceIds[0], on: monitors[0].id)
        )
        controller.layoutRefreshController.resetState()
        return Fixture(controller: controller, monitors: monitors, workspaceIds: workspaceIds)
    }
}
