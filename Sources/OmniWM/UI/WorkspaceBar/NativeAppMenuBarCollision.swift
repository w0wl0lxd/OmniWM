// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct NativeMenuBarItemMetric: Equatable, Sendable {
    let x: CGFloat
    let width: CGFloat
    let title: String
    var isMenuBarExtra = false
}

enum NativeAppMenuBarCollision {
    static let defaultMargin = WorkspaceBarGeometry.notchGap
    static let defaultHysteresis: CGFloat = 16
    static let appleMenuLeadingWidth: CGFloat = 38
    static let itemHorizontalPadding: CGFloat = 18
    static let leadingScreenInset: CGFloat = 8
    static let contiguousClusterMaxGap: CGFloat = 80
    private static let menuBarExtraSubroles: Set = ["AXMenuExtra", "AXMenuBarExtra"]
    private static let roundingTolerance: CGFloat = 0.5

    // Distance from the left edge of a display to the right edge of the app menus drawn on it.
    // macOS moves a title that does not fit left of the notch to its right side, so the gap there can be wide.
    // Pass the notch's distance from the same edge to count those titles too.
    static func menuSpan(
        items: [NativeMenuBarItemMetric],
        notchOffset: CGFloat? = nil,
        titleWidth: (String, Bool) -> CGFloat = defaultTitleWidth
    ) -> CGFloat? {
        let appItems = items.filter { !$0.isMenuBarExtra }
        let measured = appItems.filter { $0.width > 0 }.sorted { $0.x < $1.x }
        if isMeasured(items), let first = measured.first {
            let fullSpan = leadingScreenInset + (measured.map { $0.x + $0.width }.max() ?? first.x) - first.x
            if let notchOffset, fullSpan > notchOffset { return fullSpan }

            var clusterMaxX = first.x + first.width
            for item in measured.dropFirst() {
                if item.x - clusterMaxX > contiguousClusterMaxGap {
                    break
                }
                clusterMaxX = max(clusterMaxX, item.x + item.width)
            }
            return leadingScreenInset + (clusterMaxX - first.x)
        }

        // macOS zeroes the menu item frames while the menu bar is hidden, so only the titles are left to measure.
        // An item that kept its width beside them sits on the right side and is not an app menu.
        let allTitledItems = appItems.filter { !$0.title.isEmpty }
        let zeroedItems = allTitledItems.filter { $0.width <= 0 }
        let titledItems = zeroedItems.isEmpty ? allTitledItems : zeroedItems
        guard !titledItems.isEmpty else { return nil }

        var span = appleMenuLeadingWidth
        for (index, item) in titledItems.enumerated() {
            if index == 0, item.title == "Apple" || item.title == "\u{F8FF}" {
                continue
            }
            let isAppMenu = index == 1 || (index == 0 && item.title != "Apple")
            span += titleWidth(item.title, isAppMenu) + itemHorizontalPadding
        }
        return span
    }

    // Items on the right side can keep their frames while the menu bar is hidden, so the leading menu decides.
    private static func isMeasured(_ items: [NativeMenuBarItemMetric]) -> Bool {
        items.first { !$0.isMenuBarExtra }.map { $0.width > 0 } ?? false
    }

    private static func appMenuTitles(_ items: [NativeMenuBarItemMetric]) -> [String] {
        items.filter { !$0.isMenuBarExtra }.map(\.title)
    }

    // Measured frames beat the title estimate for the same menus. Hiding the menu bar must not change the verdict.
    static func retainingMeasuredFrames(
        _ next: [NativeMenuBarItemMetric],
        over previous: [NativeMenuBarItemMetric]
    ) -> [NativeMenuBarItemMetric] {
        guard !isMeasured(next),
              isMeasured(previous),
              appMenuTitles(next) == appMenuTitles(previous)
        else { return next }
        return previous
    }

    static func leftmostIslandMinX(
        panelFrames: [CGRect],
        monitorMinX: CGFloat,
        maxBoundaryX: CGFloat
    ) -> CGFloat? {
        panelFrames
            .filter { $0.width > 0 && $0.minX >= monitorMinX && $0.minX < maxBoundaryX }
            .map(\.minX)
            .min()
    }

    // The bar shrinks its islands to clear the menus, so the island edge depends on the extent it is laid out for.
    static func collides(
        menuSpan: CGFloat?,
        monitorMinX: CGFloat,
        margin: CGFloat = defaultMargin,
        currentlyCompact: Bool = false,
        hysteresis: CGFloat = defaultHysteresis,
        leftIslandMinX: (CGFloat) -> CGFloat?
    ) -> Bool {
        guard let menuSpan else { return false }
        let extent = menuSpan + (currentlyCompact ? hysteresis : 0)
        guard let islandMinX = leftIslandMinX(extent) else { return false }
        return monitorMinX + extent + margin > islandMinX + roundingTolerance
    }

    static func defaultTitleWidth(_ title: String, isBold: Bool) -> CGFloat {
        let baseFont = NSFont.menuBarFont(ofSize: 0)
        let font = isBold
            ? NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
            : baseFont
        let size = (title as NSString).size(withAttributes: [.font: font])
        return ceil(size.width)
    }

    nonisolated static func menuBar(of app: AXUIElement) -> AXUIElement? {
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef) == .success else {
            return nil
        }
        return AXUIElement.from(barRef)
    }

    nonisolated static func readItems(pid: pid_t) -> [NativeMenuBarItemMetric] {
        guard AXIsProcessTrusted() else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, MenuBarItemLocator.messagingTimeoutSeconds)
        guard let menuBar = menuBar(of: app) else { return [] }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement]
        else { return [] }
        return children.map { child in
            let frame = MenuBarItemLocator.frame(of: child) ?? .zero
            var titleRef: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(child, kAXTitleAttribute as CFString, &titleRef)
            var subroleRef: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(child, kAXSubroleAttribute as CFString, &subroleRef)
            return NativeMenuBarItemMetric(
                x: frame.minX,
                width: frame.width,
                title: titleRef as? String ?? "",
                isMenuBarExtra: (subroleRef as? String).map { menuBarExtraSubroles.contains($0) } ?? false
            )
        }
    }
}

// Reports changes to the menus of one app, on the main run loop between `attach` and `detach`.
private struct NativeAppMenuObservation: @unchecked Sendable {
    private final class Relay: Sendable {
        let onChange: @MainActor @Sendable () -> Void

        init(_ onChange: @escaping @MainActor @Sendable () -> Void) {
            self.onChange = onChange
        }
    }

    let coversMenuBar: Bool
    private let observer: AXObserver
    private let relay: Relay

    // The accessibility calls wait for the app, so create an observation off the main thread.
    init?(pid: pid_t, onChange: @escaping @MainActor @Sendable () -> Void) {
        guard AXIsProcessTrusted() else { return nil }
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            let relay = Unmanaged<Relay>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { relay.onChange() }
        }
        var created: AXObserver?
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return nil }
        let relay = Relay(onChange)
        func add(_ notifications: [String], to element: AXUIElement) -> Bool {
            AXUIElementSetMessagingTimeout(element, MenuBarItemLocator.messagingTimeoutSeconds)
            let context = Unmanaged.passUnretained(relay).toOpaque()
            let added = notifications.filter {
                AXObserverAddNotification(created, element, $0 as CFString, context) == .success
            }
            return !added.isEmpty
        }
        let app = AXUIElementCreateApplication(pid)
        let coversApp = add([kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification], to: app)
        coversMenuBar = NativeAppMenuBarCollision.menuBar(of: app).map {
            add([kAXLayoutChangedNotification, kAXCreatedNotification, kAXUIElementDestroyedNotification], to: $0)
        } ?? false
        guard coversApp || coversMenuBar else { return nil }
        observer = created
        self.relay = relay
    }

    @MainActor
    func attach() {
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    @MainActor
    func detach() {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }
}

@MainActor
final class NativeAppMenuBarWatcher {
    typealias Read = @Sendable (pid_t) -> [NativeMenuBarItemMetric]

    static let cacheTTL: Duration = .seconds(2)
    static let recheckDelay: Duration = .milliseconds(250)
    static let followUpRecheckDelay: Duration = .milliseconds(750)
    static let menuChangeDelay: Duration = .milliseconds(50)
    // An app that is still starting shows only the Apple menu and its own menu.
    private static let startingItemCount = 2
    private static let queue = DispatchQueue(label: "com.barut.OmniWM.nativeAppMenuBar", qos: .userInitiated)

    private(set) var items: [NativeMenuBarItemMetric] = []
    var onChange: (() -> Void)?
    private let read: Read
    private let clock = ContinuousClock()
    private var token: NSObjectProtocol?
    private var recheckTask: Task<Void, Never>?
    private var menuChangeTask: Task<Void, Never>?
    private var observation: NativeAppMenuObservation?
    private var observedPid: pid_t?
    private var observationGeneration = 0
    private var lastTarget: NSRunningApplication?
    private var itemsPid: pid_t?
    private var lastRefresh: ContinuousClock.Instant?
    private var generation = 0

    init(read: @escaping Read = { NativeAppMenuBarCollision.readItems(pid: $0) }) {
        self.read = read
    }

    isolated deinit {
        recheckTask?.cancel()
        menuChangeTask?.cancel()
        observation?.detach()
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }

    var isActive: Bool {
        token != nil
    }

    var targetApplication: NSRunningApplication? {
        guard let lastTarget, !lastTarget.isTerminated else { return nil }
        return lastTarget
    }

    func setActive(_ active: Bool) {
        guard active else { return stop() }
        guard token == nil else { return refreshIfStale() }
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.activated(app) }
        }
        activated(NSWorkspace.shared.frontmostApplication)
    }

    func refresh(pid: pid_t) {
        generation &+= 1
        let current = generation
        let read = read
        lastRefresh = clock.now
        Self.queue.async { [weak self] in
            let next = read(pid)
            Task { @MainActor [weak self] in
                guard let self, generation == current else { return }
                publish(next, pid: pid)
            }
        }
    }

    private func activated(_ app: NSRunningApplication?) {
        if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastTarget = app
        }
        guard let pid = targetApplication?.processIdentifier else { return }
        watch(pid: pid)
    }

    func watch(pid: pid_t) {
        cancelPendingReads()
        refresh(pid: pid)
        observeMenus(of: pid)
        recheckTask = Task { [weak self] in
            try? await Task.sleep(for: Self.recheckDelay)
            guard !Task.isCancelled else { return }
            self?.refresh(pid: pid)
            self?.observeMenus(of: pid)
            try? await Task.sleep(for: Self.followUpRecheckDelay)
            guard !Task.isCancelled, let self,
                  items.count(where: { !$0.isMenuBarExtra }) <= Self.startingItemCount
            else { return }
            refresh(pid: pid)
            observeMenus(of: pid)
        }
    }

    // Menus change in bursts, so one read covers every change within the delay.
    func menusChanged(pid: pid_t) {
        guard menuChangeTask == nil else { return }
        menuChangeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.menuChangeDelay)
            guard !Task.isCancelled, let self else { return }
            menuChangeTask = nil
            refresh(pid: pid)
        }
    }

    private func observeMenus(of pid: pid_t) {
        guard observedPid != pid else { return }
        stopObserving()
        observedPid = pid
        let current = observationGeneration
        let onMenuChange: @MainActor @Sendable () -> Void = { [weak self] in self?.menusChanged(pid: pid) }
        Self.queue.async { [weak self] in
            let next = NativeAppMenuObservation(pid: pid, onChange: onMenuChange)
            Task { @MainActor [weak self] in
                guard let self, observationGeneration == current else { return }
                next?.attach()
                observation = next
                // An app that is still starting has no menu bar to observe yet, so the next recheck tries again.
                if next?.coversMenuBar != true { observedPid = nil }
            }
        }
    }

    private func stopObserving() {
        observationGeneration &+= 1
        observation?.detach()
        observation = nil
        observedPid = nil
    }

    private func cancelPendingReads() {
        recheckTask?.cancel()
        recheckTask = nil
        menuChangeTask?.cancel()
        menuChangeTask = nil
    }

    private func refreshIfStale() {
        guard let pid = targetApplication?.processIdentifier else { return }
        if let lastRefresh, lastRefresh.duration(to: clock.now) < Self.cacheTTL { return }
        refresh(pid: pid)
    }

    private func stop() {
        cancelPendingReads()
        stopObserving()
        guard let token else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(token)
        self.token = nil
        generation &+= 1
        lastRefresh = nil
        itemsPid = nil
        items = []
    }

    private func publish(_ next: [NativeMenuBarItemMetric], pid: pid_t) {
        let previous = itemsPid == pid ? items : []
        let resolved = next.isEmpty
            ? previous
            : NativeAppMenuBarCollision.retainingMeasuredFrames(next, over: previous)
        itemsPid = pid
        guard items != resolved else { return }
        items = resolved
        onChange?()
    }
}
