// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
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
    private struct State {
        var isActive: Bool
        var isTerminated = false
        var activateCount = 0
    }

    private let pid: pid_t
    private let state: Mutex<State>

    init(pid: pid_t, isActive: Bool) {
        self.pid = pid
        state = Mutex(State(isActive: isActive))
        super.init()
    }

    override var processIdentifier: pid_t {
        pid
    }

    override var isActive: Bool {
        state.withLock { $0.isActive }
    }

    override var isTerminated: Bool {
        state.withLock { $0.isTerminated }
    }

    override var bundleIdentifier: String? {
        "test.mock-app"
    }

    override var bundleURL: URL? {
        nil
    }

    var activateCount: Int {
        state.withLock { $0.activateCount }
    }

    func markTerminated() {
        state.withLock { $0.isTerminated = true }
    }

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
        let controller = MenuAnywhereController { _, _, _, _ in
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
        let controller = MenuAnywhereController { _, _, _, _ in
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
        let controller = MenuAnywhereController { _, _, _, _ in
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
        let controller = MenuAnywhereController { _, _, _, _ in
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
        let controller = MenuAnywhereController { _, _, _, _ in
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
        let nested = NSMenuItem(title: "Nested", action: nil, keyEquivalent: "")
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
                nested.representedObject = element
                nested.submenu = submenu
                return .loaded([item, nested])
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
            submenuLoader: { _, _, _, _ in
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
        XCTAssertNil(presented?.axRootElement)
        XCTAssertNil(item.representedObject)
        XCTAssertNil(item.target)
        XCTAssertNil(item.action)
        XCTAssertNil(nested.representedObject)
        XCTAssertNil(nested.submenu)
        XCTAssertNil(submenu.axRootElement)
        XCTAssertNil(submenu.delegate)
    }

    func testResultChordsAreRewrittenOnlyWhileTheMenuTracks() throws {
        let shortcut = KeyBinding(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(controlKey))
        var port: CFMachPort?
        var wasTracking = false
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in .loaded([NSMenuItem(title: "Action", action: nil, keyEquivalent: "")]) },
            menuPresenter: { _, _ in
                guard let port, let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
                else { return XCTFail("Expected an active menu event source") }
                let mode = CFRunLoopMode(rawValue: RunLoop.Mode.eventTracking.rawValue as CFString)
                XCTAssertTrue(CFMachPortIsValid(port))
                XCTAssertTrue(CFRunLoopContainsSource(CFRunLoopGetMain(), source, mode))
                XCTAssertFalse(CFRunLoopContainsSource(CFRunLoopGetMain(), source, .defaultMode))
                wasTracking = true
            },
            createNavigationTap: { pid, placement, options, mask, _, context in
                XCTAssertNil(port)
                XCTAssertEqual(pid, getpid())
                XCTAssertEqual(placement, .tailAppendEventTap)
                XCTAssertEqual(options, .defaultTap)
                XCTAssertEqual(mask, CGEventMask(1) << CGEventType.keyDown.rawValue)
                XCTAssertNotNil(context)
                port = CFMachPortCreate(kCFAllocatorDefault, nil, nil, nil)
                return port
            },
            submenuLoader: { _, _, _, _ in .unavailable }
        )
        controller.navigationKeys = { MenuNavigationKeys(next: shortcut) }
        controller.showNativeMenu(
            for: .current, content: .application, anchor: .zero, edge: .below, visibleFrame: .zero
        )
        XCTAssertTrue(wasTracking)
        XCTAssertFalse(CFMachPortIsValid(try XCTUnwrap(port)))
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
            submenuLoader: { _, _, _, _ in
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
        appleSubmenu.identifier = NSMenu.appleSubmenuIdentifier
        let apple = NSMenuItem(title: "Apple", action: nil, keyEquivalent: "")
        apple.submenu = appleSubmenu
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
            submenuLoader: { _, _, _, _ in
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

    func testAllMenuBuiltByExtractorRoutesLeadingAppHeadingAndKeepsTrailingAppleSubmenu() {
        let menuBar = AXUIElementCreateApplication(91_700)
        let apple = AXUIElementCreateApplication(91_701)
        let appleRoot = AXUIElementCreateApplication(91_702)
        let heading = AXUIElementCreateApplication(91_703)
        let headingRoot = AXUIElementCreateApplication(91_704)
        let file = AXUIElementCreateApplication(91_705)
        let fileRoot = AXUIElementCreateApplication(91_706)
        let extractor = MenuExtractor(
            environment: MenuExtractorEnvironment(
                now: { 0 },
                readAttribute: { element, attribute, _ in
                    if attribute == kAXMenuBarAttribute as CFString { return menuBar }
                    if attribute == kAXRoleAttribute as CFString { return kAXMenuRole as String }
                    if CFEqual(element, menuBar) { return [apple, heading, file] }
                    throw MenuExtractionError.ax(.cannotComplete)
                },
                readAttributes: { element, attributes, _ in
                    let menu: (title: String, root: AXUIElement) = if CFEqual(element, apple) {
                        ("Apple", appleRoot)
                    } else if CFEqual(element, heading) {
                        ("IntelliJ IDEA", headingRoot)
                    } else {
                        ("File", fileRoot)
                    }
                    let values: [String: Any] = [
                        "AXTitle": menu.title, "AXRole": "AXMenuBarItem", "AXEnabled": true,
                        "AXChildren": [menu.root]
                    ]
                    let names = attributes as! [String]
                    return names.map { values[$0] ?? (kCFNull as Any) }
                }
            )
        )
        var opened: AXUIElement?
        let controller = MenuAnywhereController(
            menuLoader: MenuAnywhereController.makeMenuLoader(using: extractor),
            menuPresenter: { menu, _ in
                XCTAssertEqual(menu.items.map(\.title), ["IntelliJ IDEA", "File", "", "Apple"])
                guard let leading = menu.items.first, let trailing = menu.items.last,
                      let action = leading.action
                else { return XCTFail("Missing the application heading action") }
                XCTAssertNil(leading.submenu)
                XCTAssertTrue(trailing.submenu?.axRootElement.map { CFEqual($0, appleRoot) } == true)
                XCTAssertNotEqual(trailing.action, action)
                XCTAssertTrue(NSApplication.shared.sendAction(action, to: leading.target, from: leading))
            },
            usesNativeSubmenus: { _ in true },
            openNativeSubmenu: { _, element in
                opened = element
                return nil
            },
            submenuLoader: { _, _, _, _ in .unavailable }
        )

        show(.all, for: .current, with: controller)

        XCTAssertTrue(opened.map { CFEqual($0, heading) } == true)
    }

    func testAllMenuAXFailureDoesNotPresentEmptyPopup() {
        let menuBar = AXUIElementCreateApplication(91_710)
        let file = AXUIElementCreateApplication(91_711)
        for childrenAreReadable in [false, true] {
            let extractor = MenuExtractor(
                environment: MenuExtractorEnvironment(
                    now: { 0 },
                    readAttribute: { _, attribute, _ in
                        if attribute == kAXMenuBarAttribute as CFString { return menuBar }
                        guard childrenAreReadable else { throw MenuExtractionError.ax(.cannotComplete) }
                        return [file]
                    },
                    readAttributes: { _, _, _ in throw MenuExtractionError.ax(.cannotComplete) }
                )
            )
            var presented = false
            let controller = MenuAnywhereController(
                menuLoader: MenuAnywhereController.makeMenuLoader(using: extractor),
                menuPresenter: { _, _ in presented = true },
                submenuLoader: { _, _, _, _ in .unavailable }
            )

            show(.all, for: .current, with: controller)

            XCTAssertFalse(presented)
        }
    }

    func testAllMenuWithoutTitledHeadingsDoesNotPresentEmptyPopup() {
        let menuBar = AXUIElementCreateApplication(91_712)
        let untitled = AXUIElementCreateApplication(91_713)
        for headings in [[], [untitled]] {
            let extractor = MenuExtractor(
                environment: MenuExtractorEnvironment(
                    now: { 0 },
                    readAttribute: { _, attribute, _ in
                        if attribute == kAXMenuBarAttribute as CFString { return menuBar }
                        return headings
                    },
                    readAttributes: { _, attributes, _ in
                        let values: [String: Any] = ["AXRole": "AXMenuBarItem", "AXEnabled": true]
                        let names = attributes as! [String]
                        return names.map { values[$0] ?? (kCFNull as Any) }
                    }
                )
            )
            var presented = false
            let controller = MenuAnywhereController(
                menuLoader: { pid, content, target, action in
                    let result = MenuAnywhereController.makeMenuLoader(using: extractor)(pid, content, target, action)
                    guard case let .loaded(items) = result else {
                        XCTFail("The menu bar must load")
                        return result
                    }
                    XCTAssertTrue(items.isEmpty)
                    return result
                },
                menuPresenter: { _, _ in presented = true },
                submenuLoader: { _, _, _, _ in .unavailable }
            )

            show(.all, for: .current, with: controller)

            XCTAssertFalse(presented)
        }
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
                submenuLoader: { _, _, _, _ in .unavailable }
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
                submenuLoader: { _, _, _, _ in .unavailable }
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
                submenuLoader: { _, _, _, _ in .unavailable }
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
            submenuLoader: { _, _, _, _ in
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

    func testActivationRebuildRecoversTheSelectedCommandAfterMenuCleanup() throws {
        let stale = AXUIElementCreateApplication(91_701)
        let fresh = AXUIElementCreateApplication(91_702)
        let menu = NSMenu()
        let file = menu.addItem(withTitle: "File", action: nil, keyEquivalent: "")
        let submenu = rootedMenu()
        file.submenu = submenu
        let selected = submenu.addItem(withTitle: "Print…", action: nil, keyEquivalent: "")
        let selection = try XCTUnwrap(MenuAnywhereController.uniqueSelection(
            of: selected,
            allowMissingIdentifier: true
        ))
        XCTAssertEqual(selection.path, ["File", "Print…"])
        submenu.removeAllItems()
        menu.removeAllItems()

        let replacement = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let root = AXUIElementCreateApplication(91_703)
        replacement.submenu = NSMenu()
        replacement.submenu?.axRootElement = root
        let controller = MenuAnywhereController(
            menuLoader: { pid, content, _, _ in
                XCTAssertEqual(pid, 91_700)
                XCTAssertEqual(content, .application)
                return .loaded([replacement])
            },
            submenuLoader: { element, _, _, _ in
                XCTAssertTrue(CFEqual(element, root))
                let printItem = NSMenuItem(title: "Print…", action: nil, keyEquivalent: "")
                printItem.representedObject = fresh
                return .loaded([NSMenuItem(title: "Close", action: nil, keyEquivalent: ""), printItem])
            }
        )
        var attempts: [AXUIElement] = []
        controller
            .pressMenuItem(
                stale,
                selection: selection,
                pid: 91_700,
                content: .application,
                canRetry: { true }
            ) { element in
                attempts.append(element)
                return .invalidUIElement
            }
        XCTAssertEqual(attempts, [stale, fresh])
    }

    func testPendingActivationStillPressesTheOriginalOnceWithoutReloading() {
        let original = AXUIElementCreateApplication(91_710)
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in
                XCTFail("Only the active app can supply a replacement")
                return .unavailable
            },
            submenuLoader: { _, _, _, _ in .unavailable }
        )
        for result in [AXError.success, .invalidUIElement] {
            var attempts: [AXUIElement] = []
            controller.pressMenuItem(
                original, selection: (["Print…"], nil), pid: 91_710, content: .application, canRetry: { false }
            ) { element in
                attempts.append(element)
                return result
            }
            XCTAssertEqual(attempts, [original])
        }
    }

    func testActivationStopsIfFocusChangesWhileReloadingTheMenu() {
        let stale = AXUIElementCreateApplication(91_708)
        var active = true
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in
                let item = NSMenuItem(title: "Print…", action: nil, keyEquivalent: "")
                item.representedObject = AXUIElementCreateApplication(91_709)
                active = false
                return .loaded([item])
            },
            submenuLoader: { _, _, _, _ in .unavailable }
        )
        var attempts: [AXUIElement] = []
        controller.pressMenuItem(
            stale, selection: (["Print…"], nil), pid: 91_700, content: .application, canRetry: { active }
        ) { element in
            attempts.append(element)
            return .invalidUIElement
        }
        XCTAssertFalse(active)
        XCTAssertEqual(attempts, [stale])
    }

    func testActiveMenuResolvesTheSelectionOnlyAfterAnInvalidPress() {
        let stale = AXUIElementCreateApplication(91_711)
        let fresh = AXUIElementCreateApplication(91_712)
        let menu = NSMenu()
        let selected = menu.addItem(withTitle: "Save", action: nil, keyEquivalent: "")
        selected.identifier = NSUserInterfaceItemIdentifier("save:")
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in
                let item = NSMenuItem(title: "Save", action: nil, keyEquivalent: "")
                item.representedObject = fresh
                item.identifier = selected.identifier
                return .loaded([item])
            },
            submenuLoader: { _, _, _, _ in .unavailable }
        )
        var attempts: [AXUIElement] = []
        func selection() -> MenuAnywhereController.Selection? {
            XCTAssertEqual(attempts, [stale])
            return MenuAnywhereController.uniqueSelection(of: selected)
        }
        controller.pressMenuItem(
            stale, selection: selection(), pid: 91_710, content: .application, canRetry: { true }
        ) { element in
            attempts.append(element)
            return CFEqual(element, stale) ? .invalidUIElement : .success
        }
        XCTAssertEqual(attempts, [stale, fresh])
    }

    func testForegroundRetryRequiresTheSameCommandIdentifierEvenAtAUniquePath() {
        let stale = AXUIElementCreateApplication(91_713)
        let menu = NSMenu()
        let selected = menu.addItem(withTitle: "Save", action: nil, keyEquivalent: "")
        XCTAssertNil(MenuAnywhereController.uniqueSelection(of: selected))
        selected.identifier = NSUserInterfaceItemIdentifier("save:")
        let replacement = NSMenuItem(title: "Save", action: nil, keyEquivalent: "")
        replacement.representedObject = AXUIElementCreateApplication(91_714)
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in .loaded([replacement]) },
            submenuLoader: { _, _, _, _ in .unavailable }
        )
        for identifier in [nil, NSUserInterfaceItemIdentifier("saveAs:")] {
            replacement.identifier = identifier
            var attempts: [AXUIElement] = []
            controller.pressMenuItem(
                stale, selection: MenuAnywhereController.uniqueSelection(of: selected),
                pid: 91_710, content: .application, canRetry: { true }
            ) { element in
                attempts.append(element)
                return .invalidUIElement
            }
            XCTAssertEqual(attempts, [stale])
        }
    }

    func testActivationDoesNotRepeatSuccessfulOrIndeterminatePresses() {
        let stale = AXUIElementCreateApplication(91_704)
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in
                XCTFail("Only an invalid element warrants a new lookup")
                return .unavailable
            },
            submenuLoader: { _, _, _, _ in .unavailable }
        )
        for result in [AXError.success, .cannotComplete, .failure] {
            var count = 0
            controller.pressMenuItem(
                stale, selection: (["Print…"], nil), pid: 91_700, content: .application, canRetry: { true }
            ) { _ in
                count += 1
                return result
            }
            XCTAssertEqual(count, 1)
        }
    }

    func testActivationSkipsMissingDuplicateDisabledAndUnchangedTargets() {
        let stale = AXUIElementCreateApplication(91_705)
        let menu = NSMenu()
        let first = menu.addItem(withTitle: "Print…", action: nil, keyEquivalent: "")
        first.representedObject = AXUIElementCreateApplication(91_706)
        let second = menu.addItem(withTitle: "Print…", action: nil, keyEquivalent: "")
        XCTAssertNil(MenuAnywhereController.uniqueSelection(of: first, allowMissingIdentifier: true))
        let disabled = NSMenuItem(title: "Print…", action: nil, keyEquivalent: "")
        disabled.isEnabled = false
        disabled.representedObject = AXUIElementCreateApplication(91_707)
        let unchanged = NSMenuItem(title: "Print…", action: nil, keyEquivalent: "")
        unchanged.representedObject = stale
        for items in [[], [first, second], [disabled], [unchanged]] {
            let controller = MenuAnywhereController(
                menuLoader: { _, _, _, _ in .loaded(items) },
                submenuLoader: { _, _, _, _ in .unavailable }
            )
            var count = 0
            controller.pressMenuItem(
                stale, selection: (["Print…"], nil), pid: 91_700, content: .application, canRetry: { true }
            ) { _ in
                count += 1
                return .invalidUIElement
            }
            XCTAssertEqual(count, 1)
        }
    }

    func testDeferredMenuActionStopsForCancelledTrackingAndTerminatedApp() async throws {
        let element = AXUIElementCreateApplication(91_721)
        let pressed = expectation(description: "live app pressed")
        var presses: [String] = []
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
            performPress: { target, noteKey in
                XCTAssertTrue(CFEqual(target, element))
                presses.append(noteKey)
                pressed.fulfill()
                return .success
            },
            activationDelay: 0.02,
            submenuLoader: { _, _, _, _ in .unavailable }
        )

        let cancelledApp = MockRunningApplication(pid: 91_720, isActive: false)
        show(.application, for: cancelledApp, with: controller)
        XCTAssertEqual(cancelledApp.activateCount, 1)
        controller.cancelTracking()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(presses, [])

        let terminatedApp = MockRunningApplication(pid: 91_722, isActive: false)
        show(.application, for: terminatedApp, with: controller)
        XCTAssertEqual(terminatedApp.activateCount, 1)
        terminatedApp.markTerminated()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(presses, [])

        let liveApp = MockRunningApplication(pid: 91_723, isActive: false)
        show(.application, for: liveApp, with: controller)
        XCTAssertEqual(presses, [])
        await fulfillment(of: [pressed], timeout: failureBound)
        XCTAssertEqual(presses, ["performPressFailed"])
    }

    func testTerminatedAppDoesNotLoadOrPresentMenu() {
        let app = MockRunningApplication(pid: 91_724, isActive: false)
        app.markTerminated()
        var rootLoads = 0
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in
                rootLoads += 1
                return .unavailable
            },
            menuPresenter: { _, _ in XCTFail("A terminated app has no menu") },
            submenuLoader: { _, _, _, _ in .unavailable }
        )

        show(.application, for: app, with: controller)

        XCTAssertEqual(rootLoads, 0)
    }

    func testTrackedAppTerminationAndOtherAppActivationCancelTracking() {
        let app = MockRunningApplication(pid: 91_730, isActive: true)
        let otherApp = MockRunningApplication(pid: 91_731, isActive: false)
        let center = NotificationCenter()
        let menu = MenuTrackingProbe()
        let submenu = rootedMenu()
        var submenuLoads = 0
        let post: @MainActor (Notification.Name, NSRunningApplication) -> Void = { name, application in
            center.post(name: name, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: application])
        }
        let controller = MenuAnywhereController(
            menuLoader: { _, _, _, _ in
                .loaded([NSMenuItem(title: "File", action: nil, keyEquivalent: "")])
            },
            menuPresenter: { active, _ in
                XCTAssertTrue(active === menu)
                post(NSWorkspace.didTerminateApplicationNotification, otherApp)
                post(NSWorkspace.didActivateApplicationNotification, app)
                post(NSWorkspace.didActivateApplicationNotification, .current)
                XCTAssertEqual(menu.cancellationCount, 0)

                post(NSWorkspace.didActivateApplicationNotification, otherApp)
                XCTAssertEqual(menu.cancellationCount, 1)

                app.markTerminated()
                post(NSWorkspace.didTerminateApplicationNotification, app)
                XCTAssertEqual(menu.cancellationCount, 2)

                active.delegate?.menuNeedsUpdate?(submenu)
                XCTAssertTrue(submenu.items.isEmpty)
            },
            makeMenu: { menu },
            workspaceNotificationCenter: center,
            submenuLoader: { _, _, _, _ in
                submenuLoads += 1
                return .loaded([NSMenuItem(title: "Open", action: nil, keyEquivalent: "")])
            }
        )

        show(.application, for: app, with: controller)

        XCTAssertEqual(submenuLoads, 0)
        post(NSWorkspace.didTerminateApplicationNotification, app)
        post(NSWorkspace.didActivateApplicationNotification, otherApp)
        XCTAssertEqual(menu.cancellationCount, 2)
    }

    func testTimedPressAppliesAndResetsMessagingTimeout() {
        let element = AXUIElementCreateApplication(91_740)
        let pressBudget: Float = 0.5
        var timeouts: [Float] = []
        var presses: [String] = []

        MenuAnywhereController.performTimedPress(
            element,
            noteKey: "performPressFailed",
            timeout: pressBudget,
            setter: { target, timeout in
                XCTAssertTrue(CFEqual(target, element))
                timeouts.append(timeout)
                return .success
            },
            action: { target, action, noteKey in
                XCTAssertTrue(CFEqual(target, element))
                XCTAssertEqual(action as String, kAXPressAction as String)
                XCTAssertEqual(timeouts, [pressBudget])
                presses.append(noteKey)
                return .success
            }
        )

        XCTAssertEqual(timeouts, [pressBudget, 0])
        XCTAssertEqual(presses, ["performPressFailed"])
    }

    private func show(_ content: MenuContent, for app: NSRunningApplication, with controller: MenuAnywhereController) {
        controller.showNativeMenu(
            for: app, content: content, anchor: .zero, edge: .below,
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 1000)
        )
    }

    private func rootedMenu() -> NSMenu {
        let menu = NSMenu(title: "Submenu")
        menu.axRootElement = AXUIElementCreateApplication(91_500)
        return menu
    }
}
