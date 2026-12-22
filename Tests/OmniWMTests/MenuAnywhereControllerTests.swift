// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
private final class MenuTrackingProbe: NSMenu {
    private nonisolated let cancellations = Mutex(0)

    var cancellationCount: Int {
        cancellations.withLock { $0 }
    }

    override func cancelTracking() {
        cancellations.withLock { $0 += 1 }
    }
}

private final class MockRunningApplication: NSRunningApplication, @unchecked Sendable {
    private let state: Mutex<(pid: pid_t, active: Bool, terminated: Bool, activateCount: Int)>

    init(pid: pid_t, isActive: Bool = true, isTerminated: Bool = false) {
        state = Mutex((pid: pid, active: isActive, terminated: isTerminated, activateCount: 0))
        super.init()
    }

    override var processIdentifier: pid_t {
        state.withLock { $0.pid }
    }

    override var isActive: Bool {
        state.withLock { $0.active }
    }

    override var isTerminated: Bool {
        state.withLock { $0.terminated }
    }

    override var bundleIdentifier: String? {
        "test.mock-app"
    }

    override var bundleURL: URL? {
        nil
    }

    var activateCallCount: Int {
        state.withLock { $0.activateCount }
    }

    func setActive(_ active: Bool) {
        state.withLock { $0.active = active }
    }

    func setTerminated(_ terminated: Bool) {
        state.withLock { $0.terminated = terminated }
    }

    @discardableResult
    override func activate(options _: NSApplication.ActivationOptions) -> Bool {
        state.withLock { $0.activateCount += 1 }
        return true
    }
}

@MainActor
final class MenuAnywhereControllerTests: XCTestCase {
    func testLoadedItemsCommitOnceAndPreserveDisabledState() {
        let enabled = NSMenuItem(title: "Enabled", action: nil, keyEquivalent: "")
        let disabled = NSMenuItem(title: "Disabled", action: nil, keyEquivalent: "")
        disabled.isEnabled = false
        var loadCount = 0
        let controller = MenuAnywhereController { _, _, _ in
            loadCount += 1
            return .loaded([enabled, disabled])
        }
        let menu = rootedMenu()

        let delegate: NSMenuDelegate = controller
        delegate.menuWillOpen?(menu)
        XCTAssertEqual(loadCount, 0)

        controller.menuNeedsUpdate(menu)
        controller.menuNeedsUpdate(menu)

        delegate.menuWillOpen?(menu)
        XCTAssertEqual(loadCount, 1)
        XCTAssertFalse(menu.autoenablesItems)
        XCTAssertEqual(menu.items.count, 2)
        XCTAssertTrue(menu.items[0] === enabled)
        XCTAssertTrue(menu.items[1] === disabled)
        XCTAssertFalse(menu.items[1].isEnabled)
    }

    func testAuthoritativeEmptyCommitsDisabledStatusOnce() {
        var loadCount = 0
        let controller = MenuAnywhereController { _, _, _ in
            loadCount += 1
            return .loaded([])
        }
        let menu = rootedMenu()

        controller.menuNeedsUpdate(menu)
        let status = menu.items.first
        controller.menuNeedsUpdate(menu)

        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(menu.items.count, 1)
        XCTAssertTrue(menu.items.first === status)
        XCTAssertEqual(status?.title, "(No items)")
        XCTAssertFalse(status?.isEnabled ?? true)
    }

    func testUnavailableCommitsStatusAndFreshMenuCanRecover() {
        let recovered = NSMenuItem(title: "Recovered", action: nil, keyEquivalent: "")
        var loadCount = 0
        let controller = MenuAnywhereController { _, _, _ in
            loadCount += 1
            return loadCount == 1 ? .unavailable : .loaded([recovered])
        }
        let firstMenu = rootedMenu()

        controller.menuNeedsUpdate(firstMenu)
        controller.menuNeedsUpdate(firstMenu)

        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(firstMenu.items.count, 1)
        XCTAssertEqual(firstMenu.items.first?.title, "(Unavailable)")
        XCTAssertFalse(firstMenu.items.first?.isEnabled ?? true)

        let secondMenu = rootedMenu()
        controller.menuNeedsUpdate(secondMenu)

        XCTAssertEqual(loadCount, 2)
        XCTAssertEqual(secondMenu.items.count, 1)
        XCTAssertTrue(secondMenu.items.first === recovered)
    }

    func testLiteralLoadingTitleIsNotTreatedAsPlaceholder() {
        var loadCount = 0
        let controller = MenuAnywhereController { _, _, _ in
            loadCount += 1
            return .unavailable
        }
        let menu = rootedMenu()
        let item = NSMenuItem(title: "Loading...", action: nil, keyEquivalent: "")
        menu.addItem(item)

        controller.menuNeedsUpdate(menu)

        XCTAssertEqual(loadCount, 0)
        XCTAssertEqual(menu.items.count, 1)
        XCTAssertTrue(menu.items.first === item)
        XCTAssertFalse(menu.autoenablesItems)
    }

    func testRootlessMenuDoesNotLoad() {
        var loadCount = 0
        let controller = MenuAnywhereController { _, _, _ in
            loadCount += 1
            return .unavailable
        }
        let menu = NSMenu(title: "Rootless")

        controller.menuNeedsUpdate(menu)

        XCTAssertEqual(loadCount, 0)
        XCTAssertTrue(menu.items.isEmpty)
        XCTAssertFalse(menu.autoenablesItems)
    }

    func testAnchoredRootLoadsExplicitAppAndCleansItemsAfterTracking() {
        let app = NSRunningApplication.current
        let element = AXUIElementCreateApplication(91_640)
        let item = NSMenuItem(title: "Action", action: nil, keyEquivalent: "")
        let submenu = rootedMenu()
        let nestedItem = NSMenuItem(title: "Nested", action: nil, keyEquivalent: "")
        var tracking: [Bool] = []
        var rootLoads = 0
        var presented: NSMenu?
        let controller = MenuAnywhereController(
            menuLoader: { pid, content, target, action in
                rootLoads += 1
                XCTAssertEqual(pid, app.processIdentifier)
                XCTAssertEqual(content, .application)
                item.representedObject = element
                item.target = target
                item.action = action
                submenu.delegate = target as? NSMenuDelegate
                nestedItem.representedObject = element
                nestedItem.submenu = submenu
                return .loaded([item, nestedItem])
            },
            menuPresenter: { menu, _ in
                presented = menu
                XCTAssertEqual(tracking, [true])
                XCTAssertEqual(menu.items.map(\.title), ["Action", "Nested"])
                XCTAssertFalse(menu.autoenablesItems)
                XCTAssertNotNil(item.representedObject)
                XCTAssertNotNil(item.target)
                XCTAssertNotNil(item.action)
                XCTAssertNotNil(submenu.axRootElement)
                XCTAssertNotNil(submenu.delegate)
            },
            usesNativeSubmenus: { _ in false },
            submenuLoader: { _, _, _ in
                XCTFail("Root contents must load before native tracking")
                return .unavailable
            }
        )
        controller.onMenuTrackingChanged = { tracking.append($0) }

        controller.showNativeMenu(
            for: app,
            content: .application,
            anchor: CGRect(x: 500, y: 800, width: 20, height: 24),
            edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )

        XCTAssertEqual(rootLoads, 1)
        XCTAssertEqual(tracking, [true, false])
        XCTAssertTrue(presented?.items.isEmpty == true)
        XCTAssertNil(presented?.delegate)
        XCTAssertNil(item.representedObject)
        XCTAssertNil(item.target)
        XCTAssertNil(item.action)
        XCTAssertNil(nestedItem.representedObject)
        XCTAssertNil(nestedItem.submenu)
        XCTAssertNil(submenu.axRootElement)
        XCTAssertNil(submenu.delegate)
    }

    func testApplicationMenuOpensNativeSubmenuAfterTrackingEnds() {
        let app = NSRunningApplication.current
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let file = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        file.submenu = rootedMenu()
        file.representedObject = element
        let disabled = NSMenuItem(title: "Disabled", action: nil, keyEquivalent: "")
        disabled.submenu = rootedMenu()
        disabled.isEnabled = false
        var opened = 0
        var tracking: [Bool] = []
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in .loaded([file, disabled]) },
            menuPresenter: { _, _ in
                XCTAssertNil(file.submenu)
                XCTAssertNil(disabled.submenu)
                XCTAssertFalse(disabled.isEnabled)
                XCTAssertNil(disabled.action)
                guard let action = file.action else { return XCTFail("Missing File menu action") }
                XCTAssertTrue(NSApplication.shared.sendAction(action, to: file.target, from: file))
                XCTAssertEqual(tracking, [true])
            },
            usesNativeSubmenus: { _ in true },
            openNativeSubmenu: { target, item in
                XCTAssertEqual(target.processIdentifier, app.processIdentifier)
                XCTAssertTrue(CFEqual(item, element))
                XCTAssertEqual(tracking, [true, false])
                XCTAssertNil(file.representedObject)
                opened += 1
                return nil
            },
            submenuLoader: { _, _, _ in
                XCTFail("The application owns this submenu")
                return .unavailable
            }
        )
        controller.onMenuTrackingChanged = { tracking.append($0) }

        controller.showNativeMenu(
            for: app, content: .application, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )

        XCTAssertEqual(opened, 1)
    }

    func testAllMenuRoutesAppHeadingsNativelyWhileKeepingAppleSubmenu() {
        let app = NSRunningApplication.current
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let appleSubmenu = rootedMenu()
        let apple = NSMenuItem(title: "Apple", action: nil, keyEquivalent: "")
        apple.submenu = appleSubmenu
        apple.isAppleMenuItem = true
        let file = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        file.submenu = rootedMenu()
        file.representedObject = element
        var opened = 0
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in .loaded([file, .separator(), apple]) },
            menuPresenter: { _, _ in
                XCTAssertTrue(apple.submenu === appleSubmenu)
                XCTAssertNil(file.submenu)
                guard let action = file.action else { return XCTFail("Missing File menu action") }
                XCTAssertTrue(NSApplication.shared.sendAction(action, to: file.target, from: file))
            },
            usesNativeSubmenus: { _ in true },
            openNativeSubmenu: { _, item in
                XCTAssertTrue(CFEqual(item, element))
                opened += 1
                return nil
            },
            submenuLoader: { _, _, _ in
                XCTFail("The application owns this submenu")
                return .unavailable
            }
        )

        controller.showNativeMenu(
            for: app, content: .all, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )

        XCTAssertEqual(opened, 1)
    }

    func testAllMenuBuiltByExtractorRoutesLeadingAppHeadingNativelyAndKeepsTrailingAppleSubmenu() {
        let app = NSRunningApplication.current
        let menuBar = AXUIElementCreateApplication(91_700)
        let apple = AXUIElementCreateApplication(91_701)
        let appleRoot = AXUIElementCreateApplication(91_702)
        let appHeading = AXUIElementCreateApplication(91_703)
        let appRoot = AXUIElementCreateApplication(91_704)
        let file = AXUIElementCreateApplication(91_705)
        let fileRoot = AXUIElementCreateApplication(91_706)
        let extractor = MenuExtractor(
            environment: MenuExtractorEnvironment(
                now: { 0 },
                readAttribute: { element, attribute, _ in
                    if attribute == kAXMenuBarAttribute as CFString { return menuBar }
                    if attribute == kAXRoleAttribute as CFString { return kAXMenuRole as String }
                    if CFEqual(element, menuBar) { return [apple, appHeading, file] }
                    throw MenuExtractionError.ax(.cannotComplete)
                },
                readAttributes: { element, names, _ in
                    let values: [String: Any]
                    if CFEqual(element, apple) {
                        values = [
                            "AXTitle": "Apple",
                            "AXRole": "AXMenuBarItem",
                            "AXEnabled": true,
                            "AXChildren": [appleRoot]
                        ]
                    } else if CFEqual(element, appHeading) {
                        values = [
                            "AXTitle": "IntelliJ IDEA",
                            "AXRole": "AXMenuBarItem",
                            "AXEnabled": true,
                            "AXChildren": [appRoot]
                        ]
                    } else {
                        values = [
                            "AXTitle": "File",
                            "AXRole": "AXMenuBarItem",
                            "AXEnabled": true,
                            "AXChildren": [fileRoot]
                        ]
                    }
                    let keys = names as! [String]
                    return keys.map { values[$0] ?? (kCFNull as Any) }
                }
            )
        )
        var opened: AXUIElement?
        let controller = MenuAnywhereController(
            menuLoader: MenuAnywhereController.makeMenuLoaderForTesting(using: extractor),
            menuPresenter: { menu, _ in
                XCTAssertEqual(menu.items.map(\.title), ["IntelliJ IDEA", "File", "", "Apple"])
                let leadingApp = menu.items[0]
                let trailingApple = menu.items[3]
                XCTAssertNil(leadingApp.submenu)
                XCTAssertNotNil(leadingApp.action)
                XCTAssertNotNil(trailingApple.submenu)
                XCTAssertTrue(trailingApple.submenu?.axRootElement.map { CFEqual($0, appleRoot) } == true)
                XCTAssertFalse(trailingApple.target === menu.delegate)
                XCTAssertNotEqual(trailingApple.action, leadingApp.action)
                guard let action = leadingApp.action else {
                    return XCTFail("Missing leading app heading native submenu action")
                }
                XCTAssertTrue(NSApplication.shared.sendAction(action, to: leadingApp.target, from: leadingApp))
            },
            usesNativeSubmenus: { _ in true },
            openNativeSubmenu: { _, item in
                opened = item
                return nil
            }
        )

        controller.showNativeMenu(
            for: app, content: .all, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )

        XCTAssertTrue(opened.map { CFEqual($0, appHeading) } == true)
    }

    func testAllMenuAXFailureDoesNotPresentEmptyPopup() {
        let extractor = MenuExtractor(
            environment: MenuExtractorEnvironment(
                now: { 0 },
                readAttribute: { _, attribute, _ in
                    if attribute == kAXMenuBarAttribute as CFString {
                        return AXUIElementCreateApplication(91_710)
                    }
                    throw MenuExtractionError.ax(.cannotComplete)
                },
                readAttributes: { _, _, _ in [] }
            )
        )
        var presented = false
        let controller = MenuAnywhereController(
            menuLoader: MenuAnywhereController.makeMenuLoaderForTesting(using: extractor),
            menuPresenter: { _, _ in presented = true }
        )

        controller.showNativeMenu(
            for: .current, content: .all, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )

        XCTAssertFalse(presented)
    }

    func testOtherMenusKeepTheirMirroredSubmenus() {
        for (content, usesNativeSubmenus) in [(MenuContent.application, false), (.apple, true)] {
            let submenu = rootedMenu()
            let item = NSMenuItem(title: "Menu", action: nil, keyEquivalent: "")
            item.submenu = submenu
            let controller = MenuAnywhereController(
                menuLoader: { _, _, _, _ in .loaded([item]) },
                menuPresenter: { _, _ in XCTAssertTrue(item.submenu === submenu) },
                usesNativeSubmenus: { _ in usesNativeSubmenus },
                submenuLoader: { _, _, _ in .unavailable }
            )

            controller.showNativeMenu(
                for: .current, content: content, anchor: .zero, edge: .below,
                visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
            )
        }
    }

    func testAnchoredRootSeparatesEmptyAndUnavailableStatuses() {
        let cases: [(MenuSubmenuLoadResult, String)] = [
            (.loaded([]), "(No items)"),
            (.unavailable, "(Unavailable)")
        ]
        for (result, title) in cases {
            var presented = false
            let controller = MenuAnywhereController(
                menuLoader: { _, content, _, _ in
                    XCTAssertEqual(content, .apple)
                    return result
                },
                menuPresenter: { menu, _ in
                    presented = true
                    XCTAssertEqual(menu.items.count, 1)
                    XCTAssertEqual(menu.items.first?.title, title)
                    XCTAssertFalse(menu.items.first?.isEnabled ?? true)
                },
                submenuLoader: { _, _, _ in .unavailable }
            )

            controller.showNativeMenu(
                for: .current,
                content: .apple,
                anchor: CGRect(x: 500, y: 800, width: 20, height: 24),
                edge: .below,
                visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
            )

            XCTAssertTrue(presented)
        }
    }

    func testAnchoredMenuRespectsEveryBarEdgeAndVisibleScreenBounds() {
        let anchor = CGRect(x: 550, y: 500, width: 24, height: 24)
        let visibleFrame = CGRect(x: 0, y: 0, width: 1200, height: 1000)
        let edges: [PopupAttachment.Edge] = [.below, .above, .left, .right]
        for edge in edges {
            let controller = MenuAnywhereController(
                menuLoader: { _, _, _, _ in
                    .loaded([NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")])
                },
                menuPresenter: { menu, point in
                    let frame = CGRect(
                        x: point.x, y: point.y - menu.size.height,
                        width: menu.size.width, height: menu.size.height
                    )
                    XCTAssertGreaterThanOrEqual(frame.minX, visibleFrame.minX + 8)
                    XCTAssertLessThanOrEqual(frame.maxX, visibleFrame.maxX - 8)
                    XCTAssertGreaterThanOrEqual(frame.minY, visibleFrame.minY + 8)
                    XCTAssertLessThanOrEqual(frame.maxY, visibleFrame.maxY)
                    switch edge {
                    case .below: XCTAssertLessThanOrEqual(frame.maxY, anchor.minY - PopupAttachment.gap)
                    case .above: XCTAssertGreaterThanOrEqual(frame.minY, anchor.maxY + PopupAttachment.gap)
                    case .left: XCTAssertLessThanOrEqual(frame.maxX, anchor.minX - PopupAttachment.gap)
                    case .right: XCTAssertGreaterThanOrEqual(frame.minX, anchor.maxX + PopupAttachment.gap)
                    }
                },
                submenuLoader: { _, _, _ in .unavailable }
            )

            controller.showNativeMenu(
                for: .current, content: .application,
                anchor: anchor, edge: edge, visibleFrame: visibleFrame
            )
        }
    }

    func testCancellationTargetsOnlyActiveMenuAndOverlappingRequestDoesNotReload() {
        let menu = MenuTrackingProbe()
        var rootLoads = 0
        var submenuLoads = 0
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in
                rootLoads += 1
                return .loaded([NSMenuItem(title: "Menu", action: nil, keyEquivalent: "")])
            },
            menuPresenter: { active, _ in
                XCTAssertTrue(active === menu)
                guard let controller = active.delegate as? MenuAnywhereController else {
                    XCTFail("Missing menu tracking delegate")
                    return
                }
                active.axRootElement = AXUIElementCreateApplication(91_650)
                controller.menuNeedsUpdate(active)
                controller.cancelTracking()
                XCTAssertEqual(menu.cancellationCount, 1)
                controller.showNativeMenu(
                    for: .current, content: .apple,
                    anchor: .zero, edge: .below,
                    visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
                )
                XCTAssertEqual(rootLoads, 1)
            },
            makeMenu: { menu },
            submenuLoader: { _, _, _ in
                submenuLoads += 1
                return .unavailable
            }
        )
        controller.cancelTracking()
        XCTAssertEqual(menu.cancellationCount, 0)
        controller.showNativeMenu(
            for: .current, content: .application,
            anchor: CGRect(x: 500, y: 800, width: 20, height: 24), edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )
        controller.cancelTracking()

        XCTAssertEqual(rootLoads, 1)
        XCTAssertEqual(submenuLoads, 0)
        XCTAssertEqual(menu.cancellationCount, 1)
    }

    func testDelayedMenuActionCancelsOnCancelTrackingAndChecksAppLiveness() async throws {
        let app = MockRunningApplication(pid: 91_720, isActive: false, isTerminated: false)
        let element = AXUIElementCreateApplication(91_721)
        var pressedCount = 0
        let controller = MenuAnywhereController(
            menuLoader: { _, _, target, action in
                let item = NSMenuItem(title: "Save", action: action, keyEquivalent: "")
                item.target = target
                item.representedObject = element
                return .loaded([item])
            },
            menuPresenter: { menu, _ in
                guard let item = menu.items.first, let action = item.action else {
                    return XCTFail("Missing menu item action")
                }
                XCTAssertTrue(NSApplication.shared.sendAction(action, to: item.target, from: item))
            },
            performPress: { _, _ in
                pressedCount += 1
            },
            activationDelay: 0.05
        )

        controller.showNativeMenu(
            for: app, content: .application, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )
        XCTAssertEqual(app.activateCallCount, 1)
        controller.cancelTracking()
        app.setActive(true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(pressedCount, 0)

        app.setActive(false)
        controller.showNativeMenu(
            for: app, content: .application, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )
        app.setActive(true)
        app.setTerminated(true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(pressedCount, 0)

        let liveApp = MockRunningApplication(pid: 91_722, isActive: false, isTerminated: false)
        controller.showNativeMenu(
            for: liveApp, content: .application, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )
        liveApp.setActive(true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(pressedCount, 1)
    }

    func testTrackedAppTerminationCancelsMenuAndBlocksSubmenuUpdate() {
        let app = MockRunningApplication(pid: 91_730, isActive: true, isTerminated: false)
        let otherApp = MockRunningApplication(pid: 91_731, isActive: false, isTerminated: true)
        let center = NotificationCenter()
        let menu = MenuTrackingProbe()
        var submenuLoads = 0
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in
                .loaded([NSMenuItem(title: "File", action: nil, keyEquivalent: "")])
            },
            menuPresenter: { active, _ in
                XCTAssertTrue(active === menu)
                guard let delegate = active.delegate as? MenuAnywhereController else {
                    return XCTFail("Missing menu delegate")
                }
                center.post(
                    name: NSWorkspace.didTerminateApplicationNotification,
                    object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: otherApp]
                )
                center.post(
                    name: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: app]
                )
                XCTAssertEqual(menu.cancellationCount, 0)

                center.post(
                    name: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: otherApp]
                )
                XCTAssertEqual(menu.cancellationCount, 1)

                app.setTerminated(true)
                center.post(
                    name: NSWorkspace.didTerminateApplicationNotification,
                    object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: app]
                )
                XCTAssertEqual(menu.cancellationCount, 2)

                let submenu = self.rootedMenu()
                delegate.menuNeedsUpdate(submenu)
                XCTAssertTrue(submenu.items.isEmpty)
            },
            makeMenu: { menu },
            submenuLoader: { _, _, _ in
                submenuLoads += 1
                return .loaded([NSMenuItem(title: "Open", action: nil, keyEquivalent: "")])
            },
            workspaceNotificationCenter: center
        )

        controller.showNativeMenu(
            for: app, content: .application, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )

        XCTAssertEqual(submenuLoads, 0)
        XCTAssertEqual(menu.cancellationCount, 2)

        // Observer must be removed after tracking ends.
        center.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: app]
        )
        center.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: otherApp]
        )
        XCTAssertEqual(menu.cancellationCount, 2)
    }

    func testTimedPressAppliesAndResetsMessagingTimeout() {
        let element = AXUIElementCreateApplication(91_740)
        var timeouts: [Float] = []
        var performedActions: [String] = []

        MenuAnywhereController.performTimedPressForTesting(
            element,
            noteKey: "performPressFailed",
            timeout: 0.25,
            setter: { configuredElement, timeout in
                XCTAssertTrue(CFEqual(configuredElement, element))
                timeouts.append(timeout)
                return .success
            },
            action: { targetElement, action, noteKey in
                XCTAssertTrue(CFEqual(targetElement, element))
                XCTAssertEqual(action as String, "AXPress")
                performedActions.append(noteKey)
                return .success
            }
        )

        XCTAssertEqual(timeouts, [0.25, 0])
        XCTAssertEqual(performedActions, ["performPressFailed"])
    }

    private func rootedMenu() -> NSMenu {
        let menu = NSMenu(title: "Submenu")
        menu.axRootElement = AXUIElementCreateApplication(91_500)
        return menu
    }
}
