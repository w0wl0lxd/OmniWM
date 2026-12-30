// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func mergePersistedHydration(
        _ hydration: PersistedHydrationMutation,
        into plan: ActionPlan,
        existingEntry: WindowState?
    ) -> ActionPlan {
        var mergedPlan = plan
        let monitorId = hydration.monitorId

        var observedState = mergedPlan.observedState
            ?? existingEntry?.observedState
            ?? ObservedWindowState.initial(
                workspaceId: hydration.workspaceId,
                monitorId: monitorId
            )
        observedState.workspaceId = hydration.workspaceId
        observedState.monitorId = monitorId ?? observedState.monitorId
        mergedPlan.observedState = observedState

        var desiredState = mergedPlan.desiredState
            ?? existingEntry?.desiredState
            ?? DesiredWindowState.initial(
                workspaceId: hydration.workspaceId,
                monitorId: monitorId,
                disposition: hydration.targetMode
            )
        desiredState.workspaceId = hydration.workspaceId
        desiredState.monitorId = monitorId ?? desiredState.monitorId
        desiredState.disposition = hydration.targetMode
        if let floatingFrame = hydration.floatingFrame {
            desiredState.floatingFrame = floatingFrame
            desiredState.rescueEligible = true
        } else if hydration.targetMode == .floating {
            desiredState.rescueEligible = true
        }
        mergedPlan.desiredState = desiredState
        mergedPlan.lifecyclePhase = hydration.targetMode == .floating ? .floating : .tiled
        mergedPlan.persistedHydration = hydration
        mergedPlan.notes.append("persisted_hydration")
        return mergedPlan
    }

    func refreshRestoreIntentsForAllEntries() {
        world.refreshRestoreIntents(monitors: monitors)
    }

    func refreshWindowMonitorReferencesForAllEntries() {
        let context = monitorResolutionContext()
        world.refreshWindowMonitorReferences { workspaceId in
            self.monitorId(for: workspaceId, context: context)
        }
    }

    @discardableResult
    func applyPersistedHydrationMutation(
        _ hydration: PersistedHydrationMutation,
        to token: WindowToken
    ) -> Bool {
        guard let entry = windowQueries.entry(for: token) else {
            return false
        }

        let oldWorkspaceId = entry.workspaceId
        let oldMode = entry.mode
        var focusChanged = reassignHydratedWorkspaceIfNeeded(
            for: token,
            from: oldWorkspaceId,
            to: hydration.workspaceId
        )
        focusChanged = applyWindowModeMutationWithoutReconcile(
            hydration.targetMode,
            for: token,
            workspaceId: hydration.workspaceId
        ) || focusChanged
        if oldWorkspaceId != hydration.workspaceId {
            world.refreshProjectionExclusions(in: [oldWorkspaceId, hydration.workspaceId])
        } else if oldMode != hydration.targetMode, oldMode == .tiling || hydration.targetMode == .tiling {
            world.refreshProjectionExclusions(in: [hydration.workspaceId])
        }

        if let entry = windowQueries.entry(for: token) {
            var restoreIntent = StateReducer.restoreIntent(for: entry, monitors: monitors)
            restoreIntent.apply(hydration)
            world.setRestoreIntent(restoreIntent, for: token)
        }

        if let floatingFrame = hydration.floatingFrame {
            let referenceMonitor = hydration.monitorId.flatMap(monitor(byId:))
            let referenceVisibleFrame = referenceMonitor?.visibleFrame ?? floatingFrame
            let normalizedOrigin = normalizedFloatingOrigin(for: floatingFrame, in: referenceVisibleFrame)
            world.setFloatingState(
                .init(
                    lastFrame: floatingFrame,
                    normalizedOrigin: normalizedOrigin,
                    referenceMonitorId: referenceMonitor?.id,
                    restoreToFloating: true
                ),
                for: token
            )
        }

        persistedRestoreCatalogStore.noteHydrated(token, by: hydration)
        if focusChanged {
            notifySessionStateChanged()
        }
        return true
    }

    private func reassignHydratedWorkspaceIfNeeded(
        for token: WindowToken,
        from oldWorkspaceId: WorkspaceDescriptor.ID,
        to newWorkspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard oldWorkspaceId != newWorkspaceId else { return false }
        world.updateWorkspace(for: token, workspace: newWorkspaceId, monitors: monitors)
        var focusChanged = false
        if let reassignedFocus = StateReducer.reassigningFocusState(
            from: focusSessionSnapshot,
            token: token,
            sourceWorkspaceId: oldWorkspaceId,
            workspaceId: newWorkspaceId
        ) {
            let previousWorkspaceId = focusInvalidationWorkspaceId(for: focusSessionSnapshot)
            world.applyFocusSession(reassignedFocus)
            noteFocusInvalidation(
                previousWorkspaceId: previousWorkspaceId,
                currentWorkspaceId: focusInvalidationWorkspaceId(for: focusSessionSnapshot)
            )
            focusChanged = true
        }
        noteInvalidation(
            workspaceIds: [oldWorkspaceId, newWorkspaceId],
            domains: [.workspace, .layout, .focus]
        )
        return focusChanged
    }

    @discardableResult
    private func applyWindowModeMutationWithoutReconcile(
        _ mode: TrackedWindowMode,
        for token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let entry = entry(for: token) else { return false }
        let oldMode = entry.mode
        guard oldMode != mode else { return false }

        world.setMode(mode, for: token, monitors: monitors)
        let previousWorkspaceId = focusInvalidationWorkspaceId(for: focusSessionSnapshot)
        guard world.updateFocus({
            $0.reconcileRememberedFocus(afterModeChangeOf: token, in: workspaceId, to: mode)
        }) else {
            return false
        }
        noteFocusInvalidation(
            previousWorkspaceId: previousWorkspaceId,
            currentWorkspaceId: focusInvalidationWorkspaceId(for: focusSessionSnapshot)
        )
        return true
    }
}
