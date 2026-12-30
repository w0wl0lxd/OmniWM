// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceBarManager {
    func updateAppearance() {
        guard let settings else { return }
        refreshShellBarColors(settings)
    }

    func updateIslandView(
        _ island: WorkspaceBarIslandPanel,
        model: WorkspaceBarModel,
        slice: WorkspaceBarIslandSlice,
        monitorId: Monitor.ID
    ) {
        guard island.slice != slice, controller != nil else { return }
        shellHost?.removeSurfaces(for: monitorId, island: island.slice)
        island.slice = slice
        island.hostingView.rootView = makeBarView(model: model, slice: slice, monitorId: monitorId)
    }

    func topBarBottom(on monitorId: Monitor.ID) -> CGFloat? {
        guard let instance = barsByMonitor[monitorId], let settings, let controller else { return nil }
        let resolved = settings.workspaceBar.resolved(for: instance.monitor)
        guard controller.isWorkspaceBarEnabled(on: instance.monitor, resolved: resolved) else { return nil }
        switch WorkspaceBarGeometry.effectivePosition(for: instance.monitor, resolved: resolved) {
        case .overlappingMenuBar,
             .belowMenuBar:
            return [instance.primary.lastAppliedFrame, instance.secondary?.lastAppliedFrame]
                .compactMap { $0?.minY }.min()
        case .bottom,
             .left,
             .right:
            return nil
        }
    }

    func visibleBarFrames(on monitorId: Monitor.ID) -> [CGRect] {
        guard let instance = barsByMonitor[monitorId] else { return [] }
        return [instance.primary.panel, instance.secondary?.panel].compactMap { $0 }.filter(\.isVisible).map(\.frame)
    }

    func hiddenBarPanelPlacement(on monitorId: Monitor.ID) -> HiddenBarPanelPlacement? {
        guard let instance = barsByMonitor[monitorId], let attachment = popupAttachment(on: monitorId) else {
            return nil
        }
        let snapshot = instance.model.snapshot
        return HiddenBarPanelPlacement(
            attachment: attachment,
            visibleFrame: instance.monitor.visibleFrame,
            workspaceBar: HiddenBarPanelPlacement.WorkspaceBar(
                monitorId: monitorId,
                frame: instance.primary.panel.frame,
                backgroundStyle: snapshot.backgroundStyle,
                backgroundOpacity: snapshot.backgroundOpacity
            )
        )
    }

    func setHiddenBarJoin(_ join: HiddenBarPanelPlacement.Join?) {
        hiddenBarJoin = join
        for instance in barsByMonitor.values {
            let edge = hiddenBarJoinEdge(on: instance.monitor.id)
            if instance.model.hiddenBarJoinEdge != edge {
                instance.model.hiddenBarJoinEdge = edge
            }
        }
    }

    func hiddenBarJoinEdge(on monitorId: Monitor.ID) -> PopupAttachment.Edge? {
        hiddenBarJoin?.monitorId == monitorId ? hiddenBarJoin?.edge : nil
    }

    func isWorkspaceBarWindow(_ window: NSWindow) -> Bool {
        barsByMonitor.values.contains {
            $0.primary.panel === window
                || $0.secondary?.panel === window
                || $0.compactAppleMenu?.panel === window
        }
    }

    func islandContexts(
        on monitorId: Monitor.ID
    ) -> [(instance: WorkspaceBarInstance, island: WorkspaceBarIslandPanel)] {
        guard let instance = barsByMonitor[monitorId] else { return [] }
        return [(instance, instance.primary)] + (instance.secondary.map { [(instance, $0)] } ?? [])
    }

    private func makeSecondaryPanel(
        for instance: WorkspaceBarInstance,
        resolved: ResolvedBarSettings
    ) -> WorkspaceBarIslandPanel? {
        guard controller != nil else { return nil }
        let island = WorkspaceBarIslandPanel(
            panel: makePanel(screen: screenProvider(instance.monitor.displayId)),
            rootView: makeBarView(model: instance.model, slice: .secondary, monitorId: instance.monitorId),
            resolved: resolved,
            monitor: instance.monitor,
            appearance: instance.primary.panel.appearance
        )
        if let bannerWatcher { island.applyNotificationBanners(bannerWatcher.banners) }
        surfaceCoordinator.register(
            window: island.panel,
            id: instance.secondarySurfaceId(),
            policy: WorkspaceBarInstance.surfacePolicy
        )
        return island
    }

    func removeSecondaryPanel(from instance: WorkspaceBarInstance) {
        guard let secondary = instance.secondary else { return }
        dragController.cancel()
        shellHost?.removeSurfaces(for: instance.monitorId, island: .secondary)
        surfaceCoordinator.unregister(id: instance.secondarySurfaceId())
        secondary.panel.orderOut(nil)
        secondary.panel.close()
        instance.secondary = nil
    }

    func applySplitLayout(
        _ split: WorkspaceBarSplitLayout,
        resolved: ResolvedBarSettings,
        instance: WorkspaceBarInstance
    ) {
        updateIslandView(instance.primary, model: instance.model, slice: .active, monitorId: instance.monitorId)
        instance.primary.applyFrame(
            split.activeFrame,
            fittingWidth: instance.model.content.length(of: .active),
            using: frameApplier
        )
        if let secondaryFrame = split.secondaryFrame,
           let secondary = instance.secondary ?? makeSecondaryPanel(for: instance, resolved: resolved)
        {
            updateIslandView(secondary, model: instance.model, slice: .secondary, monitorId: instance.monitorId)
            secondary.applyFrame(
                secondaryFrame,
                fittingWidth: instance.model.content.length(of: .secondary),
                using: frameApplier
            )
            instance.secondary = secondary
        } else {
            removeSecondaryPanel(from: instance)
        }
    }

    func popupAttachment(on monitorId: Monitor.ID) -> PopupAttachment? {
        guard let instance = barsByMonitor[monitorId], let settings,
              instance.primary.panel.isVisible else { return nil }
        return PopupAttachment(
            sourceFrame: instance.primary.panel.frame,
            edge: settings.workspaceBar.resolved(for: instance.monitor).position.popupEdge
        )
    }
}
