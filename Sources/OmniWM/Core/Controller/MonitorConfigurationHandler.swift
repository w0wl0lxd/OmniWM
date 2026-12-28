// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
struct MonitorConfigurationHandler {
    private weak var controller: WMController?
    private let inventory: NativeSpaceInventoryController
    private var displayObserver: DisplayConfigurationObserver?
    var currentMonitorsProvider: @MainActor () -> [Monitor] = { Monitor.current() }

    init(controller: WMController, inventory: NativeSpaceInventoryController) {
        self.controller = controller
        self.inventory = inventory
    }

    mutating func stopObserving() {
        displayObserver?.stop()
        displayObserver = nil
    }

    mutating func startObserving() {
        guard let controller else { return }
        displayObserver?.stop()
        let connected = controller.serviceLifecycleManager.withheldDisplays.connected
        let observer = DisplayConfigurationObserver(
            initialMonitors: connected.isEmpty ? controller.workspaceManager.monitors : connected,
            monitorSampler: currentMonitorsProvider
        )
        observer.setConfigurationChangeHandler { change in
            EventIntake.post(.displayConfigurationChanged(change))
        }
        observer.onSampleWithoutChange = { [weak controller] in
            controller?.serviceLifecycleManager.reconcileDisplayArrangement()
        }
        displayObserver = observer
        observer.sampleNow()
    }

    // Displays can change while the machine sleeps or is locked without a screen-parameters notification.
    func reconcileOnSystemTransition() {
        displayObserver?.sampleNow()
    }

    @discardableResult
    func applyExternalTopology(_ connected: [Monitor]) -> Bool {
        guard let controller else { return false }
        let old = controller.workspaceManager.monitors
        let monitors = Monitor.isUsableConfiguration(connected)
            ? controller.withholdUnmanagedDisplays(from: connected) : old
        guard monitors != old else {
            controller.publishParkingObstacles()
            return false
        }
        commit(monitors, performPostUpdateActions: true)
        controller.serviceLifecycleManager.reconcileDisplayArrangement()
        return true
    }

    func handle(_ event: DisplayConfigurationObserver.DisplayEvent) {
        let disconnected: [Monitor.ID] = if case let .disconnected(monitorId) = event {
            [monitorId]
        } else {
            []
        }
        applyMonitorConfigurationChanged(
            currentMonitors: currentMonitorsProvider(),
            additionalDisconnectedMonitorIds: disconnected
        )
        controller?.serviceLifecycleManager.reconcileDisplayArrangement()
    }

    func handle(_ change: DisplayConfigurationObserver.ConfigurationChange) {
        applyMonitorConfigurationChanged(
            currentMonitors: currentMonitorsProvider(),
            additionalDisconnectedMonitorIds: change.disconnected
        )
        controller?.serviceLifecycleManager.reconcileDisplayArrangement()
    }

    private func handleMonitorDisconnect(monitorId: Monitor.ID) {
        guard let controller else { return }
        controller.layoutRefreshController.cleanupForMonitorDisconnect(
            displayId: monitorId.displayId,
            migrateAnimations: false
        )

        controller.workspaceManager.withEngineMutationScope {
            controller.niriEngine?.cleanupRemovedMonitor(monitorId)
        }
    }

    @discardableResult
    func refreshForServiceStart(currentMonitors: [Monitor]) -> Bool {
        ScreenCoordinateSpace.invalidateCache()
        ScreenCoordinateSpace.refreshCache()
        guard let controller else { return false }
        guard Monitor.isUsableConfiguration(currentMonitors) else { return false }
        let monitors = controller.withholdUnmanagedDisplays(from: currentMonitors)
        let topologyChanged = controller.workspaceManager.monitors != monitors
        if topologyChanged { controller.workspaceManager.applyMonitorConfigurationChange(monitors) }
        displayObserver?.syncBaselineMonitors(currentMonitors)
        controller.publishParkingObstacles()
        return topologyChanged
    }

    func applyMonitorConfigurationChanged(
        currentMonitors: [Monitor],
        performPostUpdateActions: Bool = true,
        additionalDisconnectedMonitorIds: [Monitor.ID] = []
    ) {
        ScreenCoordinateSpace.invalidateCache()
        ScreenCoordinateSpace.refreshCache()
        guard let controller else { return }
        guard Monitor.isUsableConfiguration(currentMonitors) else {
            let connected = controller.serviceLifecycleManager.withheldDisplays.connected
            displayObserver?.syncBaselineMonitors(connected.isEmpty ? controller.workspaceManager.monitors : connected)
            displayObserver?.scheduleUnusableSampleRetry()
            if performPostUpdateActions {
                inventory.schedule(reason: .monitorConfigurationChanged)
            }
            return
        }

        let managedMonitors = controller.withholdUnmanagedDisplays(from: currentMonitors)
        displayObserver?.syncBaselineMonitors(currentMonitors)
        commit(
            managedMonitors,
            performPostUpdateActions: performPostUpdateActions,
            additionalDisconnectedMonitorIds: additionalDisconnectedMonitorIds
        )
    }

    private func commit(
        _ currentMonitors: [Monitor],
        performPostUpdateActions: Bool,
        additionalDisconnectedMonitorIds: [Monitor.ID] = []
    ) {
        guard let controller else { return }
        let currentIds = Set(currentMonitors.map(\.id))
        let removedIds = Set(controller.workspaceManager.monitors.map(\.id))
            .union(additionalDisconnectedMonitorIds)
            .subtracting(currentIds)
            .sorted { $0.displayId < $1.displayId }
        for monitorId in removedIds {
            handleMonitorDisconnect(monitorId: monitorId)
        }

        let topologyChanged = controller.workspaceManager.monitors != currentMonitors
        if topologyChanged {
            controller.workspaceManager.borderBoundsObservation.invalidate()
            controller.axEventHandler.frameObservations.parkedWindowGeometryRevision &+= 1
        }
        controller.workspaceManager.applyMonitorConfigurationChange(currentMonitors)
        controller.publishParkingObstacles()
        controller.resetMouseWarpTransientState()
        controller.syncMouseWarpPolicy(for: controller.workspaceManager.monitors)
        if topologyChanged {
            controller.publishDisplayChanged()
        }
        guard performPostUpdateActions else { return }

        controller.syncMonitorsToNiriEngine()
        if topologyChanged {
            invalidateDisplayDependentLayout(controller)
        }
        controller.surfaceReconciler.noteWorldChanged()

        let focusedWsId = controller.workspaceManager.selectedManagedToken
            .flatMap { controller.workspaceManager.workspace(for: $0) }
        controller.workspaceManager.garbageCollectUnusedWorkspaces(focusedWorkspaceId: focusedWsId)

        inventory.schedule(reason: .monitorConfigurationChanged)
        controller.reapplyQuakeTerminalGeometryForMonitorChange()
        controller.refreshKeyboardModeIndicator()
    }

    private func invalidateDisplayDependentLayout(_ controller: WMController) {
        controller.workspaceManager.invalidateNiriCachedPrimarySpans()
        controller.workspaceManager.invalidateAllLayouts()
        controller.nativeFullscreenPlaceholderManager.invalidateDisplayGeometry { [weak controller] workspaceId in
            guard let controller, let monitor = controller.workspaceManager.monitor(for: workspaceId) else {
                return nil
            }
            // Must match the context that the layout projection attaches to placeholder slots.
            let scale = controller.backingScaleFactor(for: monitor)
            return NativeFullscreenDisplayContext(
                workingFrame: controller.layoutFrames(for: monitor, scale: scale).workingFrame,
                scale: scale
            )
        }
        controller.layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
    }
}
