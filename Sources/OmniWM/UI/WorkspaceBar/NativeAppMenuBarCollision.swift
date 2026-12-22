// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import SwiftUI

struct NativeMenuBarItemMetric: Equatable, Sendable {
    let x: CGFloat
    let width: CGFloat
    let title: String
    let isMenuBarExtra: Bool

    init(x: CGFloat, width: CGFloat, title: String, isMenuBarExtra: Bool = false) {
        self.x = x
        self.width = width
        self.title = title
        self.isMenuBarExtra = isMenuBarExtra
    }
}

enum NativeAppMenuBarCollision {
    static let defaultMargin: CGFloat = 12
    static let defaultHysteresis: CGFloat = 16
    static let appleMenuLeadingWidth: CGFloat = 38
    static let itemHorizontalPadding: CGFloat = 18
    static let leadingScreenInset: CGFloat = 8
    static let contiguousClusterMaxGap: CGFloat = 80

    static func menuSpan(
        items: [NativeMenuBarItemMetric],
        titleWidth: (String, Bool) -> CGFloat = defaultTitleWidth
    ) -> CGFloat? {
        let appItems = items.filter { !$0.isMenuBarExtra }
        guard !appItems.isEmpty else { return nil }

        // Only trust measured frames when the leading menu item (index 0, Apple/app menu)
        // actually has a non-zero width. When _HIHideMenuBar is active, macOS zeroes out
        // the leading app menu items while right-side extras may retain non-zero widths.
        if let leading = appItems.first, leading.width > 0 {
            let measured = appItems.filter { $0.width > 0 }.sorted { $0.x < $1.x }
            if let first = measured.first {
                var clusterMaxX = first.x + first.width
                for item in measured.dropFirst() {
                    if item.x - clusterMaxX > contiguousClusterMaxGap {
                        break
                    }
                    clusterMaxX = max(clusterMaxX, item.x + item.width)
                }
                return leadingScreenInset + (clusterMaxX - first.x)
            }
        }

        // Fallback when macOS zeroes AX menu item frames while _HIHideMenuBar is active:
        // estimate the menu bar width from the leading top-level menu titles.
        // Exclude trailing items that retained a non-zero width when leading items were zeroed,
        // as those belong to right-side extras (e.g. ControlCenter).
        let titledItems = appItems.filter { !$0.title.isEmpty && $0.width <= 0 }
        let fallbackItems = titledItems.isEmpty ? appItems.filter { !$0.title.isEmpty } : titledItems
        guard !fallbackItems.isEmpty else { return nil }

        var span = appleMenuLeadingWidth
        for (index, item) in fallbackItems.enumerated() {
            if index == 0, item.title == "Apple" || item.title == "\u{F8FF}" {
                continue
            }
            let isAppMenu = index == 1 || (index == 0 && item.title != "Apple")
            span += titleWidth(item.title, isAppMenu) + itemHorizontalPadding
        }
        return span
    }

    static func menuRightEdge(
        items: [NativeMenuBarItemMetric],
        monitorMinX: CGFloat,
        titleWidth: (String, Bool) -> CGFloat = defaultTitleWidth
    ) -> CGFloat? {
        guard let span = menuSpan(items: items, titleWidth: titleWidth) else { return nil }
        return monitorMinX + span
    }

    static func leftOfNotchIslandMinX(
        panelFrames: [CGRect],
        monitorMinX: CGFloat,
        maxBoundaryX: CGFloat
    ) -> CGFloat? {
        panelFrames
            .filter { $0.width > 0 && $0.minX >= monitorMinX && $0.minX < maxBoundaryX }
            .map(\.minX)
            .min()
    }

    static func collides(
        menuRightEdge: CGFloat?,
        leftIslandMinX: CGFloat?,
        margin: CGFloat = defaultMargin,
        currentlyCompact: Bool = false,
        hysteresis: CGFloat = defaultHysteresis
    ) -> Bool {
        guard let menuRightEdge, let leftIslandMinX else { return false }
        let threshold = currentlyCompact ? (leftIslandMinX - hysteresis) : leftIslandMinX
        return menuRightEdge + margin > threshold
    }

    static func defaultTitleWidth(_ title: String, isBold: Bool) -> CGFloat {
        let baseFont = NSFont.menuBarFont(ofSize: 0)
        let font = isBold
            ? NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
            : baseFont
        let size = (title as NSString).size(withAttributes: [.font: font])
        return ceil(size.width)
    }
}

@MainActor
final class NativeAppMenuBarWatcher {
    static let cacheTTL: Duration = .seconds(2)

    private let onChange: @MainActor () -> Void
    private let clock: ContinuousClock
    private let readMenuItemsProvider: @MainActor (pid_t) -> [NativeMenuBarItemMetric]
    private let targetPidProvider: (@MainActor () -> pid_t?)?
    private let observesSystemAX: Bool
    private var active = false
    private var activationObserver: NSObjectProtocol?
    private var axObserver: AXObserver?
    private var observedPid: pid_t = 0
    private var delayedRecheckTask: Task<Void, Never>?
    private var followUpRecheckTask: Task<Void, Never>?
    private var axCoalesceTask: Task<Void, Never>?
    private var cachedApp: NSRunningApplication?
    private var cachedMetrics: [NativeMenuBarItemMetric] = []
    private var cachedPid: pid_t = 0
    private var lastReadInstant: ContinuousClock.Instant?
    private var cacheDirty = true

    init(
        clock: ContinuousClock = ContinuousClock(),
        readMenuItems: @escaping @MainActor (pid_t) -> [NativeMenuBarItemMetric] = {
            NativeAppMenuBarWatcher.readMenuBarItems(for: $0)
        },
        targetPid: (@MainActor () -> pid_t?)? = nil,
        observesSystemAX: Bool = true,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.clock = clock
        readMenuItemsProvider = readMenuItems
        targetPidProvider = targetPid
        self.observesSystemAX = observesSystemAX
        self.onChange = onChange
    }

    isolated deinit {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        removeAXObserver()
    }

    var targetApplication: NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        {
            cachedApp = front
            return front
        }
        if let cachedApp, !cachedApp.isTerminated {
            return cachedApp
        }
        return nil
    }

    func setActive(_ shouldBeActive: Bool) {
        guard active != shouldBeActive else { return }
        active = shouldBeActive
        if shouldBeActive {
            if observesSystemAX {
                activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleAppActivation()
                    }
                }
                if let pid = targetApplication?.processIdentifier {
                    attachAXObserver(for: pid)
                }
            }
            invalidateCache()
        } else {
            if let activationObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
                self.activationObserver = nil
            }
            removeAXObserver()
            delayedRecheckTask?.cancel()
            delayedRecheckTask = nil
            followUpRecheckTask?.cancel()
            followUpRecheckTask = nil
            axCoalesceTask?.cancel()
            axCoalesceTask = nil
            invalidateCache()
        }
    }

    func invalidateCache() {
        cacheDirty = true
        lastReadInstant = nil
    }

    func handleAXMenuChange() {
        guard active else { return }
        invalidateCache()
        axCoalesceTask?.cancel()
        axCoalesceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self, self.active else { return }
            self.invalidateCache()
            self.onChange()
        }
    }

    func handleAppActivation() {
        invalidateCache()
        if observesSystemAX {
            if let pid = targetApplication?.processIdentifier {
                attachAXObserver(for: pid)
            } else {
                removeAXObserver()
            }
        }
        onChange()

        delayedRecheckTask?.cancel()
        followUpRecheckTask?.cancel()
        delayedRecheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, self.active else { return }
            self.invalidateCache()
            let items = self.currentMenuItems()
            self.onChange()
            if items.count <= 2 {
                self.followUpRecheckTask?.cancel()
                self.followUpRecheckTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(750))
                    guard !Task.isCancelled, let self, self.active else { return }
                    self.invalidateCache()
                    _ = self.currentMenuItems()
                    self.onChange()
                }
            }
        }
    }

    private func attachAXObserver(for pid: pid_t) {
        guard observesSystemAX, observedPid != pid || axObserver == nil else { return }
        removeAXObserver()
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            let watcher = Unmanaged<NativeAppMenuBarWatcher>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.handleAXMenuChange() }
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else {
            return
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.15)
        let appNotifications: [String] = [
            kAXFocusedWindowChangedNotification,
            kAXMainWindowChangedNotification
        ]
        var registeredAny = false
        for notification in appNotifications
            where AXObserverAddNotification(created, axApp, notification as CFString, context) == .success
        {
            registeredAny = true
        }
        var menuBarRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
           let menuBar = AXUIElement.from(menuBarRef)
        {
            AXUIElementSetMessagingTimeout(menuBar, 0.15)
            let menuBarNotifications: [String] = [
                kAXLayoutChangedNotification,
                kAXCreatedNotification,
                kAXUIElementDestroyedNotification
            ]
            for notification in menuBarNotifications
                where AXObserverAddNotification(created, menuBar, notification as CFString, context) == .success
            {
                registeredAny = true
            }
        }
        guard registeredAny else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        axObserver = created
        observedPid = pid
    }

    private func removeAXObserver() {
        if let axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(axObserver), .defaultMode)
            self.axObserver = nil
        }
        observedPid = 0
    }

    func currentMenuItems() -> [NativeMenuBarItemMetric] {
        guard let pid = targetPidProvider?() ?? targetApplication?.processIdentifier else { return [] }
        if active, observesSystemAX, observedPid != pid {
            attachAXObserver(for: pid)
        }
        let now = clock.now
        let isCacheFresh = !cacheDirty
            && cachedPid == pid
            && !cachedMetrics.isEmpty
            && lastReadInstant.map { $0.duration(to: now) < Self.cacheTTL } == true
        if isCacheFresh {
            return cachedMetrics
        }
        let items = readMenuItemsProvider(pid)
        if !items.isEmpty {
            cacheDirty = false
            lastReadInstant = now
            cachedPid = pid
            cachedMetrics = items
            return items
        }
        // Keep cacheDirty = true on unsuccessful/empty reads so the next refresh retries.
        cacheDirty = true
        lastReadInstant = nil
        if cachedPid == pid {
            return cachedMetrics
        }
        cachedPid = pid
        cachedMetrics = []
        return []
    }

    private static func readMenuBarItems(for pid: pid_t) -> [NativeMenuBarItemMetric] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.15)
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBar = AXUIElement.from(menuBarRef)
        else {
            return []
        }
        AXUIElementSetMessagingTimeout(menuBar, 0.15)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement]
        else {
            return []
        }

        var metrics: [NativeMenuBarItemMetric] = []
        metrics.reserveCapacity(children.count)
        for child in children {
            var subroleRef: CFTypeRef?
            let hasSubrole = AXUIElementCopyAttributeValue(child, kAXSubroleAttribute as CFString, &subroleRef) ==
                .success
            let isExtra = hasSubrole && (subroleRef as? String) == "AXMenuBarExtra"
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            var titleRef: CFTypeRef?
            var pos = CGPoint.zero
            var size = CGSize.zero
            if AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &posRef) == .success,
               let posRef, CFGetTypeID(posRef) == AXValueGetTypeID()
            {
                // swiftlint:disable:next force_cast
                AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
            }
            if AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &sizeRef) == .success,
               let sizeRef, CFGetTypeID(sizeRef) == AXValueGetTypeID()
            {
                // swiftlint:disable:next force_cast
                AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
            }
            var title = ""
            if AXUIElementCopyAttributeValue(child, kAXTitleAttribute as CFString, &titleRef) == .success,
               let text = titleRef as? String
            {
                title = text
            }
            metrics.append(NativeMenuBarItemMetric(
                x: pos.x,
                width: size.width,
                title: title,
                isMenuBarExtra: isExtra
            ))
        }
        return metrics
    }
}

private struct CompactAppleMenuButtonView: View {
    let backgroundOpacity: Double
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Image(systemName: "apple.logo")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .opacity(max(0.55, backgroundOpacity))
                .overlay(
                    Capsule()
                        .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
                )
        }
        .accessibilityLabel(Text(verbatim: "Apple and Application Menus"))
    }
}

@MainActor
final class CompactAppleMenuPanel {
    static let pillWidth: CGFloat = 34
    static let leadingInset: CGFloat = 8

    let panel: WorkspaceBarPanel
    private let hostingView: NSHostingView<CompactAppleMenuButtonView>
    private var lastAppliedFrame: NSRect?
    private var lastObservedFrame: NSRect?

    init(
        panel: WorkspaceBarPanel,
        resolved: ResolvedBarSettings,
        monitor: Monitor,
        backgroundOpacity: Double,
        appearance: NSAppearance?,
        onTap: @escaping @MainActor () -> Void
    ) {
        let rootView = CompactAppleMenuButtonView(backgroundOpacity: backgroundOpacity, onTap: onTap)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.appearance = appearance
        hostingView.appearance = appearance
        self.panel = panel
        self.hostingView = hostingView
        applySettings(resolved: resolved, monitor: monitor)
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        panel.appearance = appearance
        hostingView.appearance = appearance
    }

    func applySettings(resolved: ResolvedBarSettings, monitor _: Monitor) {
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let level = resolved.windowLevel.nsWindowLevel
        panel.level = NSWindow.Level(rawValue: max(level.rawValue, NSWindow.Level.statusBar.rawValue + 1))
    }

    func update(
        resolved: ResolvedBarSettings,
        monitor: Monitor,
        backgroundOpacity: Double,
        appearance: NSAppearance?,
        onTap: @escaping @MainActor () -> Void
    ) {
        hostingView.rootView = CompactAppleMenuButtonView(backgroundOpacity: backgroundOpacity, onTap: onTap)
        applyAppearance(appearance)
        applySettings(resolved: resolved, monitor: monitor)
    }

    func applyFrame(_ frame: NSRect, using frameApplier: (WorkspaceBarPanel, NSRect) -> Void) {
        guard lastAppliedFrame != frame || lastObservedFrame != panel.frame else { return }
        frameApplier(panel, frame)
        panel.layoutIfNeeded()
        lastAppliedFrame = frame
        lastObservedFrame = panel.frame
    }

    static func frame(
        for monitor: Monitor,
        geometry: WorkspaceBarGeometry,
        resolved: ResolvedBarSettings
    ) -> NSRect {
        let height = min(geometry.barHeight, 24)
        let barOriginY = WorkspaceBarGeometry.overMenuBarOriginY(
            monitor: monitor,
            resolved: resolved,
            barHeight: geometry.barHeight
        )
        let centeredOriginY = barOriginY + floor((geometry.barHeight - height) / 2)
        let originY = WorkspaceBarGeometry.constrainedOriginY(
            centeredOriginY,
            height: height,
            screenFrame: monitor.frame
        )
        return NSRect(
            x: monitor.frame.minX + leadingInset,
            y: originY,
            width: pillWidth,
            height: height
        )
    }

    static func surfaceId(for monitorId: Monitor.ID) -> String {
        "workspace-bar-compact-apple-\(String(describing: monitorId))"
    }
}

extension WorkspaceBarManager {
    private struct CompactAppleMenuCandidate {
        let bar: DesiredBarSurface
        let instance: WorkspaceBarInstance
        let resolved: ResolvedBarSettings
    }

    func syncCompactAppleMenu(
        for bars: [DesiredBarSurface],
        settings: SettingsStore,
        globalMenuBarHidden: Bool = false
    ) -> Bool {
        let menuItems = nativeAppMenuWatcher?.currentMenuItems() ?? []
        var eligible: [CompactAppleMenuCandidate] = []
        var anyCollides = false

        for bar in bars where bar.isRetained {
            guard let instance = barsByMonitor[bar.monitor.id] else { continue }
            let resolved = settings.workspaceBar.resolved(for: bar.monitor)
            let effectivePosition = WorkspaceBarGeometry.effectivePosition(for: bar.monitor, resolved: resolved)
            guard effectivePosition == .overlappingMenuBar,
                  !Self.coversAppMenus(resolved),
                  bar.visible,
                  monitorHasNativeMenuBar(bar.monitor)
            else {
                deactivateCompactAppleMenu(on: instance, resolved: resolved)
                continue
            }

            let maxBoundaryX = bar.monitor.notchRange?.lowerBound ?? bar.monitor.frame.midX
            let panelFrames = [instance.primary, instance.secondary]
                .compactMap { $0 }
                .map { $0.panel.frame.width > 0 ? $0.panel.frame : ($0.lastAppliedFrame ?? .zero) }
            let leftIslandMinX = NativeAppMenuBarCollision.leftOfNotchIslandMinX(
                panelFrames: panelFrames,
                monitorMinX: bar.monitor.frame.minX,
                maxBoundaryX: maxBoundaryX
            )
            let menuRightEdge = NativeAppMenuBarCollision.menuRightEdge(
                items: menuItems,
                monitorMinX: bar.monitor.frame.minX
            )
            let collides = NativeAppMenuBarCollision.collides(
                menuRightEdge: menuRightEdge,
                leftIslandMinX: leftIslandMinX,
                currentlyCompact: instance.compactAppleMenuActive
            )
            if collides { anyCollides = true }
            eligible.append(CompactAppleMenuCandidate(bar: bar, instance: instance, resolved: resolved))
        }

        // Because _HIHideMenuBar is system-wide, once any display triggers compact Apple menu
        // mode (or another monitor's full-width bar hides the menu bar), every menu-bar-bearing
        // overlapping-bar display loses its native menu bar and displays the compact Apple pill.
        let showCompact = anyCollides || globalMenuBarHidden
        for entry in eligible {
            if showCompact {
                activateCompactAppleMenu(for: entry)
            } else {
                deactivateCompactAppleMenu(on: entry.instance, resolved: entry.resolved)
            }
        }

        return anyCollides
    }

    private func deactivateCompactAppleMenu(on instance: WorkspaceBarInstance, resolved: ResolvedBarSettings) {
        let wasActive = instance.compactAppleMenuActive
        removeCompactAppleMenuPanel(from: instance)
        if wasActive {
            instance.applyPanelSettings(resolved: resolved)
        }
    }

    private func activateCompactAppleMenu(for entry: CompactAppleMenuCandidate) {
        let instance = entry.instance
        let bar = entry.bar
        let resolved = entry.resolved
        instance.compactAppleMenuActive = true
        instance.applyPanelSettings(resolved: resolved)
        let geometry = WorkspaceBarGeometry.resolve(monitor: bar.monitor, resolved: resolved, isVisible: true)
        let frame = CompactAppleMenuPanel.frame(for: bar.monitor, geometry: geometry, resolved: resolved)
        let appearance = instance.primary.panel.appearance
        let monitorId = bar.monitor.id
        let tapAction: @MainActor () -> Void = { [weak self] in
            self?.openCompactAppleMenu(on: monitorId)
        }

        if let existing = instance.compactAppleMenu {
            existing.update(
                resolved: resolved,
                monitor: bar.monitor,
                backgroundOpacity: resolved.backgroundOpacity,
                appearance: appearance,
                onTap: tapAction
            )
            existing.applyFrame(frame, using: frameApplier)
            if !existing.panel.isVisible {
                existing.panel.orderFrontRegardless()
            }
        } else {
            let panel = makePanel(screen: screenProvider(bar.monitor.displayId))
            let compact = CompactAppleMenuPanel(
                panel: panel,
                resolved: resolved,
                monitor: bar.monitor,
                backgroundOpacity: resolved.backgroundOpacity,
                appearance: appearance,
                onTap: tapAction
            )
            compact.applyFrame(frame, using: frameApplier)
            compact.panel.orderFrontRegardless()
            surfaceCoordinator.register(
                window: compact.panel,
                id: CompactAppleMenuPanel.surfaceId(for: monitorId),
                policy: WorkspaceBarInstance.surfacePolicy
            )
            instance.compactAppleMenu = compact
        }
    }

    func removeCompactAppleMenuPanel(from instance: WorkspaceBarInstance) {
        instance.compactAppleMenuActive = false
        guard let compact = instance.compactAppleMenu else { return }
        if menuMonitorId == instance.monitorId {
            MenuAnywhereController.shared.cancelTracking()
        }
        surfaceCoordinator.unregister(id: CompactAppleMenuPanel.surfaceId(for: instance.monitorId))
        compact.panel.orderOut(nil)
        compact.panel.close()
        instance.compactAppleMenu = nil
    }

    private func openCompactAppleMenu(on monitorId: Monitor.ID) {
        guard let instance = barsByMonitor[monitorId],
              let compactPanel = instance.compactAppleMenu?.panel,
              let app = nativeAppMenuWatcher?.targetApplication
        else {
            return
        }
        let anchorRect = compactPanel.frame
        let visibleFrame = instance.monitor.visibleFrame
        menuMonitorId = monitorId
        refreshAutoHide()
        defer {
            menuMonitorId = nil
            refreshAutoHide()
        }
        MenuAnywhereController.shared.showNativeMenu(
            for: app,
            content: .all,
            anchor: anchorRect,
            edge: WorkspaceBarPosition.overlappingMenuBar.popupEdge,
            visibleFrame: visibleFrame
        )
    }
}
