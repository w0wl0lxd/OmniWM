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
    typealias Selection = (path: [String], identifier: NSUserInterfaceItemIdentifier?)
    typealias SubmenuLoader = @MainActor (AXUIElement, AnyObject?, Selector?, Bool) -> MenuSubmenuLoadResult
    typealias MenuLoader = @MainActor (pid_t, MenuContent, AnyObject?, Selector?) -> MenuSubmenuLoadResult
    typealias MenuPresenter = @MainActor (NSMenu, CGPoint) -> Void
    typealias NativeSubmenuOpener = @MainActor (NSRunningApplication, AXUIElement) -> Task<Void, Never>?
    typealias PressPerformer = @MainActor (AXUIElement, String) -> AXError

    static let shared = MenuAnywhereController(extractor: MenuExtractor())

    let menuLoader: MenuLoader
    let submenuLoader: SubmenuLoader
    private let menuPresenter: MenuPresenter
    private let makeMenu: @MainActor () -> NSMenu
    private let usesNativeSubmenus: @MainActor (NSRunningApplication) -> Bool
    private let openNativeSubmenu: NativeSubmenuOpener
    let performPress: PressPerformer
    private let trackedAppObserver: MenuTrackedAppObserver
    let activationDelay: TimeInterval
    private let createNavigationTap: MenuNavigationKeys.TapFactory
    var currentSource: (NSRunningApplication, MenuContent)?
    var activeMenu: NSMenu?
    private var selectedNativeSubmenu: AXUIElement?
    private var nativeSubmenuTask: Task<Void, Never>?
    var deferredMenuActionTask: Task<Void, Never>?
    var onMenuTrackingChanged: ((Bool) -> Void)?
    var navigationKeys: @MainActor () -> MenuNavigationKeys = { .init() }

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
        createNavigationTap: @escaping MenuNavigationKeys.TapFactory = CGEvent.tapCreateForPid,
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
        self.createNavigationTap = createNavigationTap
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

    @discardableResult
    static func performTimedPress(
        _ element: AXUIElement,
        noteKey: String,
        timeout: Float = pressTimeout,
        setter: (AXUIElement, Float) -> AXError = { AXUIElementSetMessagingTimeout($0, $1) },
        action: (AXUIElement, CFString, String) -> AXError = { performAXAction($0, $1, noteKey: $2) }
    ) -> AXError {
        do {
            return try MenuAXReader.withMessagingTimeout(on: element, timeout: timeout, setter: setter) {
                action(element, kAXPressAction, noteKey)
            }
        } catch {
            FallbackFiringRecorder.shared.note(.ax, noteKey)
            guard case let MenuExtractionError.ax(result) = error else { return .failure }
            return result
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
        currentSource = (app, content)
        activeMenu = menu
        trackedAppObserver.start(trackedPID: app.processIdentifier) { [weak self] in
            self?.cancelTracking()
        }

        onMenuTrackingChanged?(true)
        let point = location(menu)
        navigationKeys().duringMenu(create: createNavigationTap) {
            menuPresenter(menu, point)
        }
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

    func cancelDeferredMenuAction() {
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
        currentSource = nil
        onMenuTrackingChanged?(false)
    }
}
