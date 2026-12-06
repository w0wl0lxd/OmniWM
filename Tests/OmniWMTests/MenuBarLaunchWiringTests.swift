// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class MenuBarLaunchWiringTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("OmniWMMenuBarLaunchTests-\(UUID().uuidString)", isDirectory: true)

    override func tearDownWithError() throws {
        retainedController = nil
        try? FileManager.default.removeItem(at: root)
    }

    // The manager holds its controller weakly, so the test keeps it alive.
    private var retainedController: WMController?

    private let monitor = Monitor(
        id: .init(displayId: 78_001),
        displayId: 78_001,
        frame: CGRect(x: 0, y: 0, width: 1_440, height: 900),
        visibleFrame: CGRect(x: 0, y: 0, width: 1_440, height: 860),
        hasNotch: false,
        name: "Display"
    )

    private func makeManager(
        barEnabled: Bool,
        fullWidth: Bool,
        position: WorkspaceBarPosition,
        menuBar: FakeMenuBarAutohide
    ) -> (WorkspaceBarManager, SettingsStore, RuntimeStateStore) {
        let state = RuntimeStateStore(directory: root.appendingPathComponent("state"), deferSaves: false)
        state.menuBarHideHold = MenuBarHideHold(previous: false)
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config"),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: state,
            autosaveEnabled: false
        )
        settings.workspaceBar.enabled = barEnabled
        settings.workspaceBar.fullWidth = fullWidth
        settings.workspaceBar.position = position
        let controller = WMController(settings: settings)
        retainedController = controller
        let manager = controller.workspaceBarManager
        manager.controller = controller
        manager.menuBarHold = MenuBarAutohideHold(system: menuBar.system, runtimeState: state)
        return (manager, settings, state)
    }

    func testLaunchRestoresTheHoldWhenNoBarHidesTheMenuBar() {
        let menuBar = FakeMenuBarAutohide()
        menuBar.preference = true
        let (manager, settings, state) = makeManager(
            barEnabled: false, fullWidth: true, position: .overlappingMenuBar, menuBar: menuBar
        )
        manager.restoreStaleMenuBarHold(settings: settings, monitors: [monitor])
        XCTAssertEqual(menuBar.preference, false)
        XCTAssertNil(state.menuBarHideHold)
    }

    func testLaunchKeepsTheHoldWhileAFullWidthBarOverlapsTheMenuBar() {
        let menuBar = FakeMenuBarAutohide()
        menuBar.preference = true
        let (manager, settings, state) = makeManager(
            barEnabled: true, fullWidth: true, position: .overlappingMenuBar, menuBar: menuBar
        )
        manager.restoreStaleMenuBarHold(settings: settings, monitors: [monitor])
        XCTAssertTrue(menuBar.calls.isEmpty)
        XCTAssertNotNil(state.menuBarHideHold)
    }

    func testLaunchRestoresTheHoldWhenTheFullWidthBarSitsAwayFromTheMenuBar() {
        let menuBar = FakeMenuBarAutohide()
        menuBar.preference = true
        let (manager, settings, state) = makeManager(
            barEnabled: true, fullWidth: true, position: .left, menuBar: menuBar
        )
        manager.restoreStaleMenuBarHold(settings: settings, monitors: [monitor])
        XCTAssertEqual(menuBar.preference, false)
        XCTAssertNil(state.menuBarHideHold)
    }
}
