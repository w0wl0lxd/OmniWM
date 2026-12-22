// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import SwiftUI

struct NativeMenuBarItemMetric: Equatable, Sendable {
    let x: CGFloat
    let width: CGFloat
    let title: String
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
        guard !items.isEmpty else { return nil }

        let measured = items.filter { $0.width > 0 }.sorted { $0.x < $1.x }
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

        // Fallback when macOS zeroes AX menu item frames while _HIHideMenuBar is active:
        // estimate the menu bar width from the top-level menu titles.
        let titledItems = items.filter { !$0.title.isEmpty }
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
    private var active = false
    private nonisolated(unsafe) var activationObserver: NSObjectProtocol?
    private var delayedRecheckTask: Task<Void, Never>?
    private var cachedApp: NSRunningApplication?
    private var cachedMetrics: [NativeMenuBarItemMetric] = []
    private var cachedPid: pid_t = 0
    private var lastReadInstant: ContinuousClock.Instant?
    private var cacheDirty = true

    init(
        clock: ContinuousClock = ContinuousClock(),
        onChange: @escaping @MainActor () -> Void
    ) {
        self.clock = clock
        self.onChange = onChange
    }

    deinit {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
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
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleAppActivation()
                }
            }
            invalidateCache()
        } else {
            if let activationObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
                self.activationObserver = nil
            }
            delayedRecheckTask?.cancel()
            delayedRecheckTask = nil
            invalidateCache()
        }
    }

    func invalidateCache() {
        cacheDirty = true
        lastReadInstant = nil
    }

    private func handleAppActivation() {
        invalidateCache()
        onChange()

        delayedRecheckTask?.cancel()
        delayedRecheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, self.active else { return }
            self.invalidateCache()
            self.onChange()
        }
    }

    func currentMenuItems() -> [NativeMenuBarItemMetric] {
        guard let app = targetApplication else { return [] }
        let pid = app.processIdentifier
        let now = clock.now
        let isCacheFresh = !cacheDirty
            && cachedPid == pid
            && !cachedMetrics.isEmpty
            && lastReadInstant.map { $0.duration(to: now) < Self.cacheTTL } == true
        if isCacheFresh {
            return cachedMetrics
        }
        let items = Self.readMenuBarItems(for: pid)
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
            metrics.append(NativeMenuBarItemMetric(x: pos.x, width: size.width, title: title))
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

    init(
        panel: WorkspaceBarPanel,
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
    }

    func update(backgroundOpacity: Double, appearance: NSAppearance?, onTap: @escaping @MainActor () -> Void) {
        hostingView.rootView = CompactAppleMenuButtonView(backgroundOpacity: backgroundOpacity, onTap: onTap)
        panel.appearance = appearance
        hostingView.appearance = appearance
    }

    func applyFrame(_ frame: NSRect, using frameApplier: (WorkspaceBarPanel, NSRect) -> Void) {
        guard lastAppliedFrame != frame || panel.frame != frame else { return }
        frameApplier(panel, frame)
        panel.layoutIfNeeded()
        lastAppliedFrame = frame
    }

    static func frame(for monitor: Monitor, geometry: WorkspaceBarGeometry) -> NSRect {
        let height = min(geometry.barHeight, 24)
        let originY = geometry.originY(for: monitor) + floor((geometry.barHeight - height) / 2)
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
    func syncCompactAppleMenu(for bars: [DesiredBarSurface], settings: SettingsStore) -> Bool {
        let menuItems = nativeAppMenuWatcher?.currentMenuItems() ?? []
        var anyCompactActive = false

        for bar in bars where bar.isRetained {
            guard let instance = barsByMonitor[bar.monitor.id] else { continue }
            let resolved = settings.workspaceBar.resolved(for: bar.monitor)
            let effectivePosition = WorkspaceBarGeometry.effectivePosition(for: bar.monitor, resolved: resolved)
            guard effectivePosition == .overlappingMenuBar,
                  !Self.coversAppMenus(resolved),
                  bar.visible
            else {
                removeCompactAppleMenuPanel(from: instance)
                continue
            }

            let maxBoundaryX = bar.monitor.notchRange?.lowerBound ?? bar.monitor.frame.midX
            let panelFrames = [instance.primary.panel.frame, instance.secondary?.panel.frame].compactMap { $0 }
            let leftIslandMinX = NativeAppMenuBarCollision.leftOfNotchIslandMinX(
                panelFrames: panelFrames,
                monitorMinX: bar.monitor.frame.minX,
                maxBoundaryX: maxBoundaryX
            )
            let menuRightEdge = NativeAppMenuBarCollision.menuRightEdge(
                items: menuItems,
                monitorMinX: bar.monitor.frame.minX
            )
            let shouldCompact = NativeAppMenuBarCollision.collides(
                menuRightEdge: menuRightEdge,
                leftIslandMinX: leftIslandMinX,
                currentlyCompact: instance.compactAppleMenuActive
            )

            guard shouldCompact else {
                removeCompactAppleMenuPanel(from: instance)
                continue
            }

            anyCompactActive = true
            instance.compactAppleMenuActive = true
            let geometry = WorkspaceBarGeometry.resolve(monitor: bar.monitor, resolved: resolved, isVisible: true)
            let frame = CompactAppleMenuPanel.frame(for: bar.monitor, geometry: geometry)
            let appearance = instance.primary.panel.appearance
            let monitorId = bar.monitor.id
            let tapAction: @MainActor () -> Void = { [weak self] in
                self?.openCompactAppleMenu(on: monitorId)
            }

            if let existing = instance.compactAppleMenu {
                existing.update(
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

        return anyCompactActive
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
