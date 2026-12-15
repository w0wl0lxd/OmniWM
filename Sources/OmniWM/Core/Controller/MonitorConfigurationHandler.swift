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
        displayObserver = nil
    }

    mutating func startObserving() {
        guard let controller else { return }
        let observer = DisplayConfigurationObserver(
            initialMonitors: controller.workspaceManager.monitors,
            monitorSampler: currentMonitorsProvider
        )
        observer.setConfigurationChangeHandler { change in
            EventIntake.post(.displayConfigurationChanged(change))
        }
        displayObserver = observer
        observer.sampleNow()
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
    }

    func handle(_ change: DisplayConfigurationObserver.ConfigurationChange) {
        applyMonitorConfigurationChanged(
            currentMonitors: currentMonitorsProvider(),
            additionalDisconnectedMonitorIds: change.disconnected
        )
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
        guard controller.workspaceManager.monitors != currentMonitors else { return false }
        controller.workspaceManager.applyMonitorConfigurationChange(currentMonitors)
        return true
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
            if performPostUpdateActions {
                inventory.schedule(reason: .monitorConfigurationChanged)
            }
            return
        }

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
        controller.resetMouseWarpTransientState()
        controller.syncMouseWarpPolicy(for: controller.workspaceManager.monitors)
        if topologyChanged {
            controller.publishDisplayChanged()
        }
        guard performPostUpdateActions else { return }

        controller.syncMonitorsToNiriEngine()
        controller.surfaceReconciler.noteWorldChanged()

        let focusedWsId = controller.workspaceManager.selectedManagedToken
            .flatMap { controller.workspaceManager.workspace(for: $0) }
        controller.workspaceManager.garbageCollectUnusedWorkspaces(focusedWorkspaceId: focusedWsId)

        inventory.schedule(reason: .monitorConfigurationChanged)
        controller.reapplyQuakeTerminalGeometryForMonitorChange()
        controller.refreshKeyboardModeIndicator()
    }
}
