// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

private struct CompactAppleMenuButtonView: View {
    let backgroundOpacity: Double
    let onTap: @MainActor () -> Void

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
    static let maximumHeight: CGFloat = 24
    static let extent = leadingInset + pillWidth

    let panel: WorkspaceBarPanel
    private let hostingView: NSHostingView<CompactAppleMenuButtonView>
    private var lastAppliedFrame: NSRect?
    private var lastObservedFrame: NSRect?

    init(panel: WorkspaceBarPanel, backgroundOpacity: Double, onTap: @escaping @MainActor () -> Void) {
        let rootView = CompactAppleMenuButtonView(backgroundOpacity: backgroundOpacity, onTap: onTap)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        self.panel = panel
        self.hostingView = hostingView
    }

    func update(
        backgroundOpacity: Double,
        matching bar: WorkspaceBarPanel,
        onTap: @escaping @MainActor () -> Void
    ) {
        hostingView.rootView = CompactAppleMenuButtonView(backgroundOpacity: backgroundOpacity, onTap: onTap)
        applyAppearance(bar.appearance)
        panel.collectionBehavior = bar.collectionBehavior
        if panel.level != bar.level { panel.level = bar.level }
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        panel.appearance = appearance
        hostingView.appearance = appearance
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
        let height = min(geometry.barHeight, maximumHeight)
        let barOriginY = WorkspaceBarGeometry.overMenuBarOriginY(
            monitor: monitor,
            resolved: resolved,
            barHeight: geometry.barHeight
        )
        return NSRect(
            x: monitor.frame.minX + leadingInset,
            y: barOriginY + floor((geometry.barHeight - height) / 2),
            width: pillWidth,
            height: height
        )
    }

    static func surfaceId(for monitorId: Monitor.ID) -> String {
        "workspace-bar-compact-apple-\(String(describing: monitorId))"
    }
}

struct LaidOutWorkspaceBar {
    let surface: DesiredBarSurface
    let instance: WorkspaceBarInstance
    let resolved: ResolvedBarSettings
    let snapshot: WorkspaceBarSnapshot
}

extension WorkspaceBarManager {
    var hasCompactAppleMenu: Bool {
        barsByMonitor.values.contains(where: \.compactAppleMenuActive)
    }

    func updateAppMenuWatchers(for bars: [DesiredBarSurface], settings: SettingsStore) {
        menuTitles?.setActive(bars.contains {
            let mode = settings.workspaceBar.resolved(for: $0.monitor).notchMode
            return mode.isSplit || mode == .rightOfNotch
        })
        nativeAppMenuWatcher?.setActive(bars.contains { bar in
            bar.isRetained && sitsBesideNativeAppMenus(
                settings.workspaceBar.resolved(for: bar.monitor), on: bar.monitor
            )
        })
    }

    private func sitsBesideNativeAppMenus(_ resolved: ResolvedBarSettings, on monitor: Monitor) -> Bool {
        WorkspaceBarGeometry.effectivePosition(for: monitor, resolved: resolved) == .overlappingMenuBar
            && !Self.coversAppMenus(resolved, menuBarHidden: menuBarHiddenByShellBars)
            && monitorHasNativeMenuBar(monitor)
    }

    func updateMenuBarHold(hadCompactAppleMenu: Bool) {
        menuBarHold?.update(hiding: menuBarHiddenByShellBars || hasCompactAppleMenu)
        if hadCompactAppleMenu, !hasCompactAppleMenu { recheckMenuTitlesAfterMenuBarReturns() }
    }

    // Hiding the menu bar hides it on every display, so menus that collapse on one display collapse on all of them.
    func settleCompactAppleMenus(on bars: [LaidOutWorkspaceBar]) {
        let beside = bars.map { $0.surface.visible && sitsBesideNativeAppMenus($0.resolved, on: $0.surface.monitor) }
        let collapses = zip(bars, beside).contains { bar, isBeside in
            isBeside && nativeMenusCollide(on: bar.surface.monitor, instance: bar.instance, resolved: bar.resolved)
        }
        var changed = false
        for (bar, isBeside) in zip(bars, beside) {
            let active = collapses && isBeside
            guard syncCompactAppleMenu(on: bar, active: active) else { continue }
            updateBarFrameAndPosition(
                for: bar.surface.monitor,
                resolved: bar.resolved,
                snapshot: bar.snapshot,
                instance: bar.instance
            )
            changed = true
        }
        if changed { shellHost?.updateBars() }
    }

    // Returns true when the bar has to be laid out again because its native menus collapsed or came back.
    private func syncCompactAppleMenu(on bar: LaidOutWorkspaceBar, active: Bool) -> Bool {
        let wasActive = bar.instance.compactAppleMenuActive
        if active {
            bar.instance.compactAppleMenuActive = true
            showCompactAppleMenuPanel(on: bar.surface.monitor, instance: bar.instance, resolved: bar.resolved)
        } else {
            removeCompactAppleMenuPanel(from: bar.instance)
        }
        return wasActive != active
    }

    private func nativeMenusCollide(
        on monitor: Monitor,
        instance: WorkspaceBarInstance,
        resolved: ResolvedBarSettings
    ) -> Bool {
        let notchMinX = monitor.hasNotch ? monitor.notchRange?.lowerBound : nil
        let notchOffset = notchMinX.map { $0 - monitor.frame.minX }
        let menuSpan = NativeAppMenuBarCollision.menuSpan(
            items: nativeAppMenuWatcher?.items ?? [],
            notchOffset: notchOffset
        )
        // Menus that run past the notch can also reach an island on its right side.
        let passesNotch = menuSpan.flatMap { span in notchOffset.map { span > $0 } } ?? false
        let boundaryX = passesNotch ? monitor.frame.maxX : notchMinX ?? monitor.frame.midX
        return NativeAppMenuBarCollision.collides(
            menuSpan: menuSpan,
            monitorMinX: monitor.frame.minX,
            currentlyCompact: instance.compactAppleMenuActive
        ) { extent in
            let geometry = WorkspaceBarGeometry.resolve(
                monitor: monitor,
                resolved: resolved,
                isVisible: true,
                menuTitleExtent: extent
            )
            return NativeAppMenuBarCollision.leftmostIslandMinX(
                panelFrames: instance.islandFrames(geometry: geometry, monitor: monitor, resolved: resolved),
                monitorMinX: monitor.frame.minX,
                maxBoundaryX: boundaryX
            )
        }
    }

    private func showCompactAppleMenuPanel(
        on monitor: Monitor,
        instance: WorkspaceBarInstance,
        resolved: ResolvedBarSettings
    ) {
        let monitorId = monitor.id
        let onTap: @MainActor () -> Void = { [weak self] in self?.openCompactAppleMenu(on: monitorId) }
        let compact = instance.compactAppleMenu ?? CompactAppleMenuPanel(
            panel: makePanel(screen: screenProvider(monitor.displayId)),
            backgroundOpacity: resolved.backgroundOpacity,
            onTap: onTap
        )
        compact.update(
            backgroundOpacity: resolved.backgroundOpacity,
            matching: instance.primary.panel,
            onTap: onTap
        )
        let frame = CompactAppleMenuPanel.frame(
            for: monitor,
            geometry: barGeometry(for: monitor, resolved: resolved),
            resolved: resolved
        )
        compact.applyFrame(frame, using: frameApplier)
        guard instance.compactAppleMenu == nil else { return }
        instance.compactAppleMenu = compact
        surfaceCoordinator.register(
            window: compact.panel,
            id: CompactAppleMenuPanel.surfaceId(for: monitorId),
            policy: WorkspaceBarInstance.surfacePolicy
        )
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

    // The title extent was read while the menu bar was hidden, so read it again once macOS has drawn the menus.
    private func recheckMenuTitlesAfterMenuBarReturns() {
        menuBarReturnRecheck?.cancel()
        menuBarReturnRecheck = Task { [weak self] in
            try? await Task.sleep(for: NativeAppMenuBarWatcher.recheckDelay)
            guard !Task.isCancelled, let self, let watcher = nativeAppMenuWatcher, watcher.isActive,
                  let pid = watcher.targetApplication?.processIdentifier
            else { return }
            watcher.refresh(pid: pid)
            if let menuTitles, menuTitles.isActive { menuTitles.refresh(pid: pid) }
        }
    }

    private func openCompactAppleMenu(on monitorId: Monitor.ID) {
        guard let instance = barsByMonitor[monitorId],
              let compactPanel = instance.compactAppleMenu?.panel,
              let app = nativeAppMenuWatcher?.targetApplication
        else { return }
        menuMonitorId = monitorId
        refreshAutoHide()
        defer {
            menuMonitorId = nil
            refreshAutoHide()
        }
        MenuAnywhereController.shared.showNativeMenu(
            for: app,
            content: .all,
            anchor: compactPanel.frame,
            edge: WorkspaceBarPosition.overlappingMenuBar.popupEdge,
            visibleFrame: instance.monitor.visibleFrame
        )
    }
}
