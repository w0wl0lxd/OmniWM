// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class WorkspaceReorderTests: XCTestCase {
    func testReorderDownSwapsIDsAndKeepsWindowAssignment() throws {
        let monitor = makeMonitor()
        let manager = makeManager(monitor: monitor, layouts: [.niri, .niri, .niri])
        let first = try XCTUnwrap(manager.workspaceId(named: "1"))
        let second = try XCTUnwrap(manager.workspaceId(named: "2"))
        let token = addWindow(pid: 973_101, windowId: 973_201, workspaceId: first, manager: manager)

        XCTAssertEqual(manager.workspaces(on: monitor.id).map(\.id), [first, second, try third(manager)])
        XCTAssertEqual(manager.reorderWorkspace(first, by: 1), second)

        XCTAssertEqual(manager.workspaces(on: monitor.id).map(\.id), [second, first, try third(manager)])
        XCTAssertEqual(manager.descriptor(for: first)?.name, "2")
        XCTAssertEqual(manager.descriptor(for: second)?.name, "1")
        XCTAssertEqual(manager.workspaceId(named: "1"), second)
        XCTAssertEqual(manager.workspaceId(named: "2"), first)
        XCTAssertEqual(manager.workspace(for: token), first)
    }

    func testReorderUpMovesTowardTheStartAndStopsAtTheEdges() throws {
        let monitor = makeMonitor()
        let manager = makeManager(monitor: monitor, layouts: [.niri, .niri, .niri])
        let ids = try (1 ... 3).map { try XCTUnwrap(manager.workspaceId(named: String($0))) }

        XCTAssertNil(manager.reorderWorkspace(ids[0], by: -1))
        XCTAssertNil(manager.reorderWorkspace(ids[2], by: 1))
        XCTAssertNil(manager.reorderWorkspace(ids[1], by: 0))
        XCTAssertEqual(manager.reorderWorkspace(ids[2], by: -1), ids[1])
        XCTAssertEqual(manager.workspaces(on: monitor.id).map(\.id), [ids[0], ids[2], ids[1]])
    }

    func testReorderRefusesNeighboursWithDifferentLayouts() throws {
        let monitor = makeMonitor()
        let manager = makeManager(monitor: monitor, layouts: [.niri, .dwindle, .niri])
        let ids = try (1 ... 3).map { try XCTUnwrap(manager.workspaceId(named: String($0))) }

        XCTAssertNil(manager.reorderWorkspace(ids[0], by: 1))
        XCTAssertNil(manager.reorderWorkspace(ids[1], by: 1))
        XCTAssertEqual(manager.workspaces(on: monitor.id).map(\.id), ids)
    }

    func testReorderActionsAreUnassignedAndMapToIPCWords() throws {
        for (id, action, name) in [
            ("reorderWorkspaceUp", WorkspaceAction.reorderUp, IPCWorkspaceCommandName.reorderUp),
            ("reorderWorkspaceDown", WorkspaceAction.reorderDown, IPCWorkspaceCommandName.reorderDown)
        ] {
            let spec = try XCTUnwrap(ActionCatalog.spec(for: id))
            XCTAssertEqual(spec.command, .workspace(action))
            XCTAssertEqual(spec.defaultBinding, .unassigned)
            XCTAssertEqual(spec.layoutCompatibility, .shared)
            XCTAssertEqual(spec.ipcCommandName, .workspace(name))
            XCTAssertEqual(action.ipcCommandName(), .workspace(name))
        }
        XCTAssertEqual(IPCWorkspaceCommandName.reorderUp.rawValue, "reorder-workspace-up")
        XCTAssertEqual(IPCWorkspaceCommandName.reorderDown.rawValue, "reorder-workspace-down")
        XCTAssertEqual(
            IPCAutomationManifest.commandDescriptors(matching: ["reorder-workspace", "down"]).first?.name,
            .workspace(.reorderDown)
        )
    }

    func testReorderCommandsRoundTripThroughIPCRequests() throws {
        for name in [IPCWorkspaceCommandName.reorderUp, .reorderDown] {
            let request = try IPCCommandRequest(name: .workspace(name))
            XCTAssertEqual(request, .workspace(name == .reorderUp ? .reorderUp : .reorderDown))
            XCTAssertThrowsError(try IPCCommandRequest(name: .workspace(name), argumentValues: [.integer(1)]))
        }
    }

    private func third(_ manager: WorkspaceManager) throws -> WorkspaceDescriptor.ID {
        try XCTUnwrap(manager.workspaceId(named: "3"))
    }

    private func makeMonitor() -> Monitor {
        let displayId = CGDirectDisplayID(973_001)
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        return Monitor(
            id: .init(displayId: displayId),
            displayId: displayId,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "Reorder"
        )
    }

    private func makeManager(monitor: Monitor, layouts: [LayoutType]) -> WorkspaceManager {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OmniWMWorkspaceReorderTests-\(UUID().uuidString)",
            isDirectory: true
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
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
        settings.workspaces.configurations = layouts.enumerated().map { index, layout in
            WorkspaceConfiguration(name: String(index + 1), monitorAssignment: .main, layoutType: layout)
        }
        let manager = WorkspaceManager(settings: settings)
        manager.applyMonitorConfigurationChange([monitor])
        manager.applySettings()
        return manager
    }

    private func addWindow(
        pid: pid_t,
        windowId: Int,
        workspaceId: WorkspaceDescriptor.ID,
        manager: WorkspaceManager
    ) -> WindowToken {
        manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
    }
}
