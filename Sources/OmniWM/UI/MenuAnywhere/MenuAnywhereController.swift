// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@preconcurrency import AppKit
@preconcurrency import ApplicationServices

enum MenuSubmenuLoadResult {
    case loaded([NSMenuItem])
    case unavailable
}

@MainActor
final class MenuAnywhereController: NSObject, NSMenuDelegate {
    typealias SubmenuLoader = @MainActor (AXUIElement, AnyObject?, Selector?, Bool) -> MenuSubmenuLoadResult
    typealias MenuLoader = @MainActor (pid_t, MenuContent, AnyObject?, Selector?) -> MenuSubmenuLoadResult
    typealias MenuPresenter = @MainActor (NSMenu, CGPoint) -> Void
    typealias NativeSubmenuOpener = @MainActor (NSRunningApplication, AXUIElement) -> Task<Void, Never>?
    typealias PressPerformer = @MainActor (AXUIElement, String) -> Void

    static let shared = MenuAnywhereController(extractor: MenuExtractor())

    private let menuLoader: MenuLoader
    private let submenuLoader: SubmenuLoader
    private let menuPresenter: MenuPresenter
    private let makeMenu: @MainActor () -> NSMenu
    private let usesNativeSubmenus: @MainActor (NSRunningApplication) -> Bool
    private let openNativeSubmenu: NativeSubmenuOpener
    private let performPress: PressPerformer
    private let trackedAppObserver: MenuTrackedAppObserver
    private let activationDelay: TimeInterval
    private var currentApp: NSRunningApplication?
    private var activeMenu: NSMenu?
    private var selectedNativeSubmenu: AXUIElement?
    private var nativeSubmenuTask: Task<Void, Never>?
    private var deferredMenuActionTask: Task<Void, Never>?
    var onMenuTrackingChanged: ((Bool) -> Void)?

    private static let kAXPressAction = "AXPress" as CFString
    private static let appActivationDelay: TimeInterval = 0.1
    private static let pressTimeout: Float = 0.25

    convenience init(extractor: MenuExtractor) {
        self.init(
            menuLoader: Self.makeMenuLoader(using: extractor),
            submenuLoader: { root, target, action, isAppleMenu in
                do {
                    let items = try extractor.buildSubmenu(
                        from: root,
                        target: target,
                        action: action,
                        isAppleMenu: isAppleMenu
                    )
                    return .loaded(items)
                } catch {
                    return .unavailable
                }
            }
        )
    }

    convenience init(submenuLoader: @escaping SubmenuLoader) {
        self.init(menuLoader: Self.makeMenuLoader(using: MenuExtractor()), submenuLoader: submenuLoader)
    }

    init(
        menuLoader: @escaping MenuLoader,
        menuPresenter: @escaping MenuPresenter = { menu, location in
            menu.popUp(positioning: nil, at: location, in: nil)
        },
        makeMenu: @escaping @MainActor () -> NSMenu = { NSMenu() },
        usesNativeSubmenus: @escaping @MainActor (NSRunningApplication) -> Bool = MenuAnywhereController
            .bundlesJetBrainsScreenMenu,
        openNativeSubmenu: @escaping NativeSubmenuOpener = MenuAnywhereController.scheduleNativeSubmenu,
        performPress: @escaping PressPerformer = { MenuAnywhereController.performTimedPress($0, noteKey: $1) },
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        activationDelay: TimeInterval = MenuAnywhereController.appActivationDelay,
        submenuLoader: @escaping SubmenuLoader
    ) {
        self.menuLoader = menuLoader
        self.menuPresenter = menuPresenter
        self.makeMenu = makeMenu
        self.usesNativeSubmenus = usesNativeSubmenus
        self.openNativeSubmenu = openNativeSubmenu
        self.performPress = performPress
        trackedAppObserver = MenuTrackedAppObserver(notificationCenter: workspaceNotificationCenter)
        self.activationDelay = activationDelay
        self.submenuLoader = submenuLoader
        super.init()
    }

    private static func bundlesJetBrainsScreenMenu(_ app: NSRunningApplication) -> Bool {
        guard app.bundleIdentifier?.hasPrefix("com.jetbrains.") == true, let bundle = app.bundleURL else {
            return false
        }
        return FileManager.default.fileExists(
            atPath: bundle.appendingPathComponent("Contents/bin/libmacscreenmenu64.dylib").path
        )
    }

    static func makeMenuLoader(using extractor: MenuExtractor) -> MenuLoader {
        { pid, content, target, action in
            guard let menuBar = extractor.getMenuBar(for: pid) else { return .unavailable }
            do {
                return .loaded(
                    try extractor.buildMenu(from: menuBar, content: content, target: target, action: action)
                )
            } catch {
                return .unavailable
            }
        }
    }

    static func performTimedPress(
        _ element: AXUIElement,
        noteKey: String,
        timeout: Float = pressTimeout,
        setter: (AXUIElement, Float) -> AXError = { AXUIElementSetMessagingTimeout($0, $1) },
        action: (AXUIElement, CFString, String) -> AXError = { performAXAction($0, $1, noteKey: $2) }
    ) {
        do {
            _ = try MenuAXReader.withMessagingTimeout(on: element, timeout: timeout, setter: setter) {
                action(element, kAXPressAction, noteKey)
            }
        } catch {
            FallbackFiringRecorder.shared.note(.ax, noteKey)
        }
    }

    isolated deinit {
        cancelNativeSubmenu()
        cancelDeferredMenuAction()
    }

    func showNativeMenu() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        showNativeMenu(for: app, content: .all) { _ in NSEvent.mouseLocation }
    }

    func showNativeMenu(
        for app: NSRunningApplication,
        content: MenuContent,
        anchor: CGRect,
        edge: PopupAttachment.Edge,
        visibleFrame: CGRect
    ) {
        showNativeMenu(for: app, content: content) { menu in
            let frame = PopupAttachment(sourceFrame: anchor, edge: edge)
                .frame(size: menu.size, visibleFrame: visibleFrame)
            return CGPoint(x: frame.minX, y: frame.maxY)
        }
    }

    func cancelTracking() {
        selectedNativeSubmenu = nil
        cancelNativeSubmenu()
        cancelDeferredMenuAction()
        activeMenu?.cancelTracking()
    }

    private func showNativeMenu(
        for app: NSRunningApplication,
        content: MenuContent,
        location: (NSMenu) -> CGPoint
    ) {
        guard activeMenu == nil, !app.isTerminated else { return }
        cancelNativeSubmenu()
        cancelDeferredMenuAction()
        let result = menuLoader(
            app.processIdentifier, content, self, #selector(menuAction(_:))
        )
        if content == .all {
            guard case let .loaded(items) = result, !items.isEmpty else { return }
        }

        let menu = makeMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        populate(menu, with: result)
        if content != .apple, usesNativeSubmenus(app) {
            routeNativeSubmenus(in: menu)
        }
        currentApp = app
        activeMenu = menu
        trackedAppObserver.start(trackedPID: app.processIdentifier) { [weak self] in
            self?.cancelTracking()
        }

        onMenuTrackingChanged?(true)
        menuPresenter(menu, location(menu))
        let selection = selectedNativeSubmenu
        selectedNativeSubmenu = nil
        cleanupActiveMenu()
        if let selection { nativeSubmenuTask = openNativeSubmenu(app, selection) }
    }

    private func routeNativeSubmenus(in menu: NSMenu) {
        for item in menu.items {
            guard let submenu = item.submenu, submenu.identifier != NSMenu.appleSubmenuIdentifier else { continue }
            item.submenu = nil
            if item.isEnabled {
                item.target = self
                item.action = #selector(selectNativeSubmenu(_:))
            }
        }
    }

    @objc private func selectNativeSubmenu(_ sender: NSMenuItem) {
        guard let activeMenu, sender.menu === activeMenu, sender.isEnabled else { return }
        selectedNativeSubmenu = sender.representedObject.flatMap { AXUIElement.from($0 as CFTypeRef) }
    }

    private static func scheduleNativeSubmenu(
        _ app: NSRunningApplication,
        _ element: AXUIElement
    ) -> Task<Void, Never>? {
        guard !app.isTerminated else { return nil }
        if !app.isActive { app.activate(options: []) }
        return Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.appActivationDelay))
            guard !Task.isCancelled, app.isActive, !app.isTerminated else { return }
            performTimedPress(element, noteKey: "nativeSubmenuPressFailed")
        }
    }

    private func cancelNativeSubmenu() {
        nativeSubmenuTask?.cancel()
        nativeSubmenuTask = nil
    }

    private func cancelDeferredMenuAction() {
        deferredMenuActionTask?.cancel()
        deferredMenuActionTask = nil
    }

    private func cleanupActiveMenu() {
        trackedAppObserver.stop()
        guard let menu = activeMenu else { return }

        cleanupMenuItems(menu.items)
        menu.removeAllItems()
        menu.delegate = nil
        menu.axRootElement = nil
        activeMenu = nil
        currentApp = nil
        onMenuTrackingChanged?(false)
    }

    private func cleanupMenuItems(_ items: [NSMenuItem]) {
        for item in items {
            if let submenu = item.submenu {
                cleanupMenuItems(submenu.items)
                submenu.removeAllItems()
                submenu.delegate = nil
                submenu.axRootElement = nil
                item.submenu = nil
            }
            item.representedObject = nil
            item.target = nil
            item.action = nil
        }
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let representedObject = sender.representedObject,
              let element = AXUIElement.from(representedObject as CFTypeRef),
              let app = currentApp, !app.isTerminated
        else { return }

        cancelDeferredMenuAction()
        let delay = activationDelay
        let performPress = performPress
        if !app.isActive {
            app.activate(options: [])
            deferredMenuActionTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, !app.isTerminated else { return }
                performPress(element, "performPressFailed")
            }
        } else {
            performPress(element, "performPressFailed")
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === activeMenu { return }
        menu.autoenablesItems = false
        if let currentApp, currentApp.isTerminated { return }
        guard menu.items.isEmpty, let root = menu.axRootElement else { return }

        let isAppleMenu = menu.identifier == NSMenu.appleSubmenuIdentifier
        populate(menu, with: submenuLoader(root, self, #selector(menuAction(_:)), isAppleMenu))
    }

    private func populate(_ menu: NSMenu, with result: MenuSubmenuLoadResult) {
        switch result {
        case let .loaded(items) where !items.isEmpty:
            items.forEach(menu.addItem)
        case .loaded:
            menu.addItem(statusItem(title: "(No items)"))
        case .unavailable:
            menu.addItem(statusItem(title: "(Unavailable)"))
        }
    }

    private func statusItem(title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
