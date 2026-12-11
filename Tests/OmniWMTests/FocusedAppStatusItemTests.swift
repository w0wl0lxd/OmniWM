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

    private static func testAutosaveName() -> String {
        "omniwm_test_focused_\(UUID().uuidString)"
    }

    private static func discard(_ item: FocusedAppStatusItem, autosaveName: String) {
        item.remove()
        UserDefaults.standard.removeObject(forKey: StatusItemPersistence.preferredPositionKey(for: autosaveName))
        StatusItemPersistence.clearVisibilityPreferences(autosaveName: autosaveName)
    }

    func testRemovingTheItemCanResetItsStoredHiddenState() throws {
        let suite = "FocusedAppStatusItemTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let name = Self.testAutosaveName()
        let key = try XCTUnwrap(StatusItemPersistence.visibilityKeys(for: name).first)
        let item = FocusedAppStatusItem { _ in }
        item.install(autosaveName: name)
        addTeardownBlock { Self.discard(item, autosaveName: name) }
        defaults.set(false, forKey: key)
        item.remove()
        XCTAssertEqual(defaults.object(forKey: key) as? Bool, false)
        item.install(autosaveName: name)
        item.remove(resettingStoredVisibility: defaults)
        XCTAssertNil(defaults.object(forKey: key))
    }

    func testTheItemShowsTruncatedNamesAndAFallbackSymbol() throws {
        let name = Self.testAutosaveName()
        let item = FocusedAppStatusItem { _ in }
        item.install(autosaveName: name)
        addTeardownBlock { Self.discard(item, autosaveName: name) }
        XCTAssertEqual(item.statusItem?.autosaveName, name)
        XCTAssertEqual(item.title, "")
        XCTAssertNotNil(item.statusItem?.button?.image)
        item.update(appName: "Xcode")
        XCTAssertEqual(item.title, "Xcode")
        XCTAssertNil(item.statusItem?.button?.image)
        item.update(appName: "A Very Long Application Name")
        XCTAssertEqual(item.title, StatusBarController.truncatedStatusBarAppName("A Very Long Application Name"))
        item.update(appName: nil)
        XCTAssertEqual(item.title, "")
        let placeholder = try XCTUnwrap(item.statusItem?.button?.image)
        item.update(appName: nil)
        XCTAssertTrue(item.statusItem?.button?.image === placeholder)
        item.update(appName: "")
        XCTAssertTrue(item.statusItem?.button?.image === placeholder)
        item.update(appName: "Xcode")
        item.update(appName: nil)
        XCTAssertTrue(item.statusItem?.button?.image === placeholder)
        item.remove()
        XCTAssertNil(item.statusItem)
    }

    func testRefreshWorkspacesReusesCachedFocusedAppItemAndUpdatesBothItemsFromOneSummary() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "FocusedAppSharedSummary")
        controller.hotkeysEnabled = false
        controller.settings.workspaceBar.enabled = false
        controller.settings.hiddenBar.enabled = false
        controller.settings.statusBar.enabled = true
        controller.settings.statusBar.showLayout = true
        controller.settings.statusBar.showWorkspaceName = true
        controller.settings.statusBar.focusedAppItem = true
        let suite = "FocusedAppStatusItemTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let statusBar = StatusBarController(
            settings: controller.settings,
            controller: controller,
            hiddenBarController: controller.hiddenBarController,
            statusItemDefaults: defaults
        )
        controller.statusBarController = statusBar
        let name = Self.testAutosaveName()
        statusBar.focusedAppAutosaveName = name
        addTeardownBlock {
            statusBar.cleanup()
            UserDefaults.standard.removeObject(forKey: StatusItemPersistence.preferredPositionKey(for: name))
            StatusItemPersistence.clearVisibilityPreferences(autosaveName: name)
            defaults.removePersistentDomain(forName: suite)
        }
        statusBar.setup()
        let focusedItem = try XCTUnwrap(statusBar.focusedAppItem)
        let placeholder = try XCTUnwrap(focusedItem.statusItem?.button?.image)
        let mainButton = try XCTUnwrap(statusBar.statusButton)
        let initialMainTitle = mainButton.title

        statusBar.refreshWorkspaces()
        XCTAssertTrue(focusedItem.statusItem?.button?.image === placeholder)
        XCTAssertEqual(mainButton.title, initialMainTitle)
    }

    func testTheMenuOffersTheFocusCommandsAndRunsThem() throws {
        var performed: [HotkeyCommand] = []
        let name = Self.testAutosaveName()
        let item = FocusedAppStatusItem { performed.append($0) }
        item.install(autosaveName: name)
        addTeardownBlock { Self.discard(item, autosaveName: name) }
        let menu = try XCTUnwrap(item.statusItem?.menu)
        XCTAssertEqual(
            menu.items.compactMap { $0.representedObject as? HotkeyCommand },
            FocusedAppStatusItem.menuCommands
        )
        XCTAssertEqual(menu.items.map(\.title), FocusedAppStatusItem.menuCommands.map(\.displayName))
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
        let name = Self.testAutosaveName()
        statusBar.focusedAppAutosaveName = name
        addTeardownBlock {
            statusBar.cleanup()
            UserDefaults.standard.removeObject(forKey: StatusItemPersistence.preferredPositionKey(for: name))
            StatusItemPersistence.clearVisibilityPreferences(autosaveName: name)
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
        XCTAssertEqual(item.statusItem?.autosaveName, name)
        XCTAssertEqual(item.title, "Safari")
        XCTAssertNotNil(statusBar.statusButton)
        XCTAssertTrue(controller.statusBarRefreshIsEnabled)

        focused.name = "Ghostty"
        statusBar.refreshWorkspaces()
        XCTAssertEqual(item.title, "Ghostty")

        let key = try XCTUnwrap(StatusItemPersistence.visibilityKeys(for: name).first)
        defaults.set(false, forKey: key)
        controller.settings.statusBar.focusedAppItem = false
        statusBar.applyStatusItemVisibility()
        XCTAssertNil(statusBar.focusedAppItem)
        XCTAssertNil(item.statusItem)
        XCTAssertNil(defaults.object(forKey: key))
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
