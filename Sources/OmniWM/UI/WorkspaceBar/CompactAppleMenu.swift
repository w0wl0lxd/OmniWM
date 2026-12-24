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
        guard lastAppliedFrame != frame || panel.frame != frame else { return }
        frameApplier(panel, frame)
        panel.layoutIfNeeded()
        lastAppliedFrame = frame
    }

    static func frame(
        for monitor: Monitor,
        geometry: WorkspaceBarGeometry,
        resolved: ResolvedBarSettings
    ) -> NSRect {
        let height = min(geometry.barHeight, maximumHeight)
        let barOriginY = WorkspaceBarGeometry.constrainedOriginY(
            geometry.originY(for: monitor) + CGFloat(resolved.yOffset),
            height: geometry.barHeight,
            screenFrame: monitor.frame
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
    }

    func updateMenuBarHold(hadCompactAppleMenu: Bool) {
        menuBarHold?.update(hiding: menuBarHiddenByShellBars || hasCompactAppleMenu)
        if hadCompactAppleMenu, !hasCompactAppleMenu { recheckMenuTitlesAfterMenuBarReturns() }
    }

    func settleCompactAppleMenu(
        for bar: DesiredBarSurface,
        resolved: ResolvedBarSettings,
        snapshot: WorkspaceBarSnapshot
    ) {
        guard let instance = barsByMonitor[bar.monitor.id],
              syncCompactAppleMenu(for: bar, instance: instance, resolved: resolved)
        else { return }
        updateBarFrameAndPosition(for: bar.monitor, resolved: resolved, snapshot: snapshot, instance: instance)
        shellHost?.updateBars()
    }

    // Returns true when the bar has to be laid out again because its native menus collapsed or came back.
    private func syncCompactAppleMenu(
        for bar: DesiredBarSurface,
        instance: WorkspaceBarInstance,
        resolved: ResolvedBarSettings
    ) -> Bool {
        let wasActive = instance.compactAppleMenuActive
        guard bar.visible, sitsBesideNativeAppMenus(resolved, on: bar.monitor),
              nativeMenusCollide(on: bar.monitor, instance: instance, resolved: resolved)
        else {
            removeCompactAppleMenuPanel(from: instance)
            return wasActive
        }
        instance.compactAppleMenuActive = true
        showCompactAppleMenuPanel(on: bar.monitor, instance: instance, resolved: resolved)
        return !wasActive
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
