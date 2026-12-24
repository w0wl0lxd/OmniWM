// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceCatalogMaintenanceTests: XCTestCase {
    func testGarbageCollectionPreservesVisibleEmptyWorkspaceOnEachMonitor() throws {
        let (manager, monitors) = makeManager()
        let first = try XCTUnwrap(manager.createDynamicWorkspace(named: "91", on: monitors[0].id))
        let second = try XCTUnwrap(manager.createDynamicWorkspace(named: "92", on: monitors[1].id))
        let unused = try XCTUnwrap(manager.createDynamicWorkspace(named: "93", on: monitors[0].id))
        let focused = try XCTUnwrap(manager.createDynamicWorkspace(named: "94", on: monitors[0].id))
        manager.assignWorkspaceToMonitor(first.id, monitorId: monitors[0].id)
        manager.assignWorkspaceToMonitor(second.id, monitorId: monitors[1].id)
        XCTAssertTrue(manager.setActiveWorkspace(first.id, on: monitors[0].id))
        XCTAssertTrue(manager.setActiveWorkspace(second.id, on: monitors[1].id))

        manager.garbageCollectUnusedWorkspaces(focusedWorkspaceId: focused.id)

        XCTAssertNotNil(manager.descriptor(for: first.id))
        XCTAssertNotNil(manager.descriptor(for: second.id))
        XCTAssertNotNil(manager.descriptor(for: focused.id))
        XCTAssertNil(manager.descriptor(for: unused.id))
        XCTAssertEqual(manager.activeWorkspace(on: monitors[0].id)?.id, first.id)
        XCTAssertEqual(manager.activeWorkspace(on: monitors[1].id)?.id, second.id)

        manager.garbageCollectUnusedWorkspaces(focusedWorkspaceId: nil)

        XCTAssertNotNil(manager.descriptor(for: first.id))
        XCTAssertNotNil(manager.descriptor(for: second.id))
        XCTAssertNil(manager.descriptor(for: focused.id))
    }

    func testSwappingConfiguredWorkspaceNumbersKeepsWindowsWithTheirRows() throws {
        let (manager, monitors) = makeManager()
        let chat = WorkspaceConfiguration(name: "3", displayName: "chat")
        let dev = WorkspaceConfiguration(name: "9", displayName: "dev")
        apply([chat, dev], to: manager)
        let chatId = try XCTUnwrap(manager.workspaceId(named: "3"))
        let devId = try XCTUnwrap(manager.workspaceId(named: "9"))
        let chatWindow = addWindow(1, to: chatId, in: manager)
        let devWindow = addWindow(2, to: devId, in: manager)
        XCTAssertTrue(manager.setActiveWorkspace(devId, on: monitors[0].id))

        apply([renamed(chat, "9"), renamed(dev, "3")], to: manager)

        XCTAssertEqual(manager.workspace(for: chatWindow), chatId)
        XCTAssertEqual(manager.workspace(for: devWindow), devId)
        XCTAssertEqual(manager.descriptor(for: chatId)?.name, "9")
        XCTAssertEqual(manager.descriptor(for: devId)?.name, "3")
        XCTAssertEqual(manager.workspaceId(for: "9", createIfMissing: false), chatId)
        XCTAssertEqual(manager.workspaceId(for: "3", createIfMissing: false), devId)
        XCTAssertEqual(manager.workspaces.map(\.name), ["3", "9"])
        XCTAssertEqual(manager.activeWorkspace(on: monitors[0].id)?.id, devId)
    }

    func testRenumberedWorkspaceReplacesAnEmptyWorkspaceWhoseRowWasRemoved() throws {
        let (manager, _) = makeManager()
        let removed = WorkspaceConfiguration(name: "3")
        let dev = WorkspaceConfiguration(name: "9")
        apply([removed, dev], to: manager)
        let removedId = try XCTUnwrap(manager.workspaceId(named: "3"))
        let devId = try XCTUnwrap(manager.workspaceId(named: "9"))
        let window = addWindow(1, to: devId, in: manager)

        apply([renamed(dev, "3")], to: manager)

        XCTAssertNil(manager.descriptor(for: removedId))
        XCTAssertEqual(manager.workspaceId(named: "3"), devId)
        XCTAssertNil(manager.workspaceId(named: "9"))
        XCTAssertEqual(manager.workspace(for: window), devId)
    }

    func testRenumberingNeverMergesIntoAnOccupiedWorkspaceWhoseRowWasRemoved() throws {
        let (manager, _) = makeManager()
        let removed = WorkspaceConfiguration(name: "3")
        let dev = WorkspaceConfiguration(name: "9")
        let mail = WorkspaceConfiguration(name: "10")
        apply([removed, dev, mail], to: manager)
        let removedId = try XCTUnwrap(manager.workspaceId(named: "3"))
        let devId = try XCTUnwrap(manager.workspaceId(named: "9"))
        let mailId = try XCTUnwrap(manager.workspaceId(named: "10"))
        let removedWindow = addWindow(1, to: removedId, in: manager)
        let devWindow = addWindow(2, to: devId, in: manager)
        let mailWindow = addWindow(3, to: mailId, in: manager)

        apply([renamed(dev, "3"), renamed(mail, "9")], to: manager)

        XCTAssertEqual(manager.workspace(for: removedWindow), removedId)
        XCTAssertEqual(manager.workspace(for: devWindow), devId)
        XCTAssertEqual(manager.workspace(for: mailWindow), mailId)
        XCTAssertEqual(manager.workspaceId(named: "3"), removedId)
        XCTAssertEqual(manager.workspaceId(named: "9"), devId)
        XCTAssertEqual(manager.workspaceId(named: "10"), mailId)
    }

    private func renamed(_ row: WorkspaceConfiguration, _ name: String) -> WorkspaceConfiguration {
        var row = row
        row.name = name
        return row
    }

    private func apply(_ rows: [WorkspaceConfiguration], to manager: WorkspaceManager) {
        manager.settings.workspaces.configurations = WorkspaceSettings.normalizedConfigurations(rows)
        manager.applySettings()
    }

    private func addWindow(
        _ index: Int, to workspaceId: WorkspaceDescriptor.ID, in manager: WorkspaceManager
    ) -> WindowToken {
        let token = WindowToken(pid: pid_t(913_000 + index), windowId: 913_100 + index)
        return manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token), pid: token.pid, windowId: token.windowId, to: workspaceId
        )
    }

    private func makeManager() -> (manager: WorkspaceManager, monitors: [Monitor]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMWorkspaceCatalogMaintenance-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false),
            runtimeState: RuntimeStateStore(directory: directory.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: false
        )
        let manager = WorkspaceManager(settings: settings)
        let monitors = (0 ... 1).map { index in
            let displayId = CGDirectDisplayID(91_080 + index)
            let frame = CGRect(x: index * 1600, y: 0, width: 1600, height: 900)
            return Monitor(
                id: .init(displayId: displayId), displayId: displayId, frame: frame, visibleFrame: frame,
                hasNotch: false, name: "Catalog Maintenance \(index)"
            )
        }
        manager.applyMonitorConfigurationChange(monitors)
        return (manager, monitors)
    }
}
