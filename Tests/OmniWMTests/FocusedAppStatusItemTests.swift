// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class FocusedAppStatusItemTests: XCTestCase {
    func testOwnedItemsKeepStableAutosaveNames() {
        XCTAssertEqual(StatusItemPersistence.OwnedItem.main.autosaveName, "omniwm_main")
        XCTAssertEqual(StatusItemPersistence.OwnedItem.focusedApp.autosaveName, "omniwm_focused_app")
        XCTAssertTrue(StatusItemPersistence.OwnedItem.main.isMandatory)
        XCTAssertFalse(StatusItemPersistence.OwnedItem.focusedApp.isMandatory)
    }

    func testAStalePositionOfOneItemLeavesTheOtherItemAlone() throws {
        let suite = "FocusedAppStatusItemTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let main = StatusItemPersistence.preferredPositionKey(for: "omniwm_main")
        let focused = StatusItemPersistence.preferredPositionKey(for: "omniwm_focused_app")
        defaults.set(120.0, forKey: main)
        defaults.set(99999.0, forKey: focused)
        let frames = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        XCTAssertTrue(StatusItemPersistence.clearInvalidOwnedPreferredPositions(
            defaults: defaults,
            screenFrames: frames
        ))
        XCTAssertEqual(defaults.object(forKey: main) as? Double, 120.0)
        XCTAssertNil(defaults.object(forKey: focused))
        XCTAssertFalse(StatusItemPersistence.clearInvalidOwnedPreferredPositions(
            defaults: defaults,
            screenFrames: frames
        ))
    }

    func testOnlyTheMandatoryItemHasItsHiddenVisibilityRepaired() throws {
        let suite = "FocusedAppStatusItemTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mainKey = try XCTUnwrap(StatusItemPersistence.visibilityKeys(for: "omniwm_main").first)
        let focusedKey = try XCTUnwrap(StatusItemPersistence.visibilityKeys(for: "omniwm_focused_app").first)
        defaults.set(false, forKey: mainKey)
        defaults.set(false, forKey: focusedKey)
        XCTAssertTrue(StatusItemPersistence.clearInvalidOwnedVisibilityPreferences(defaults: defaults))
        XCTAssertNil(defaults.object(forKey: mainKey))
        XCTAssertEqual(defaults.object(forKey: focusedKey) as? Bool, false)
    }

    func testTheItemShowsTruncatedNamesAndAFallbackSymbol() throws {
        let item = FocusedAppStatusItem { _ in }
        item.install()
        addTeardownBlock { item.remove() }
        XCTAssertEqual(item.statusItem?.autosaveName, "omniwm_focused_app")
        XCTAssertEqual(item.title, "")
        XCTAssertNotNil(item.statusItem?.button?.image)
        item.update(appName: "Xcode")
        XCTAssertEqual(item.title, "Xcode")
        XCTAssertNil(item.statusItem?.button?.image)
        item.update(appName: "A Very Long Application Name")
        XCTAssertEqual(item.title, StatusBarController.truncatedStatusBarAppName("A Very Long Application Name"))
        item.update(appName: nil)
        XCTAssertEqual(item.title, "")
        item.remove()
        XCTAssertNil(item.statusItem)
    }

    func testTheMenuOffersTheFocusCommandsAndRunsThem() throws {
        var performed: [HotkeyCommand] = []
        let item = FocusedAppStatusItem { performed.append($0) }
        item.install()
        addTeardownBlock { item.remove() }
        let menu = try XCTUnwrap(item.statusItem?.menu)
        XCTAssertEqual(
            menu.items.compactMap { $0.representedObject as? HotkeyCommand },
            FocusedAppStatusItem.menuCommands
        )
        XCTAssertEqual(menu.items.map(\.title), FocusedAppStatusItem.menuCommands.map(\.localizedDisplayName))
        let first = try XCTUnwrap(menu.items.first)
        let action = try XCTUnwrap(first.action)
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: first.target, from: first))
        XCTAssertEqual(performed, [.focus(.left)])
    }

    func testSettingGatesTheItemAndFocusChangesUpdateItsTitle() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "FocusedAppItem")
        controller.hotkeysEnabled = false
        controller.settings.workspaceBar.enabled = false
        controller.settings.hiddenBar.enabled = false
        controller.settings.statusBar.showLayout = false
        controller.settings.statusBar.showWorkspaceName = false
        let suite = "FocusedAppStatusItemTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let statusBar = StatusBarController(
            settings: controller.settings,
            controller: controller,
            hiddenBarController: controller.hiddenBarController,
            statusItemDefaults: defaults
        )
        controller.statusBarController = statusBar
        addTeardownBlock {
            statusBar.cleanup()
            defaults.removePersistentDomain(forName: suite)
        }
        let focused = FocusedNameBox("Safari")
        statusBar.focusedAppNameProvider = { focused.name }
        statusBar.setup()
        XCTAssertFalse(controller.settings.statusBar.focusedAppItem)
        XCTAssertNil(statusBar.focusedAppItem)
        XCTAssertFalse(controller.statusBarRefreshIsEnabled)

        controller.settings.statusBar.focusedAppItem = true
        statusBar.applyStatusItemVisibility()
        let item = try XCTUnwrap(statusBar.focusedAppItem)
        XCTAssertEqual(item.statusItem?.autosaveName, "omniwm_focused_app")
        XCTAssertEqual(item.title, "Safari")
        XCTAssertNotNil(statusBar.statusButton)
        XCTAssertTrue(controller.statusBarRefreshIsEnabled)

        focused.name = "Ghostty"
        statusBar.refreshWorkspaces()
        XCTAssertEqual(item.title, "Ghostty")

        controller.settings.statusBar.focusedAppItem = false
        statusBar.applyStatusItemVisibility()
        XCTAssertNil(statusBar.focusedAppItem)
        XCTAssertNil(item.statusItem)
        XCTAssertNotNil(statusBar.statusButton)
    }
}

@MainActor
private final class FocusedNameBox {
    var name: String?

    init(_ name: String?) {
        self.name = name
    }
}
