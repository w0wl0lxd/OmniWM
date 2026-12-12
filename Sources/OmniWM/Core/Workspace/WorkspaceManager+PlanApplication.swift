// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func applyActionPlan(
        _ plan: ActionPlan,
        to token: WindowToken?
    ) -> ActionPlan {
        var resolvedPlan = plan
        resolvedPlan.restoreIntent = nil

        if let restoreRefresh = plan.restoreRefresh {
            applyRestoreRefresh(restoreRefresh)
        }

        applyPlannedFocusAndViewport(plan)

        if let topologyTransition = plan.topologyTransition {
            applyTopologyTransition(topologyTransition)
            notifySessionStateChanged()
        }

        guard let token else {
            if resolvedPlan.restoreRefresh?.refreshRestoreIntents == true || resolvedPlan.topologyTransition != nil {
                schedulePersistedWindowRestoreCatalogSave()
            }
            return resolvedPlan
        }

        if let persistedHydration = plan.persistedHydration {
            _ = applyPersistedHydrationMutation(persistedHydration, to: token)
        }

        if let restoreIntent = applyPlannedWindowState(plan, to: token) {
            resolvedPlan.restoreIntent = restoreIntent
        }
        if !resolvedPlan.isEmpty {
            if resolvedPlan.isManagedReplacementMetadataOnly {
                scheduleDeferredPersistedWindowRestoreCatalogSave()
            } else {
                schedulePersistedWindowRestoreCatalogSave()
            }
        }

        return resolvedPlan
    }

    @discardableResult
    func applyFocusReconcileEvent(_ event: WMEvent) -> Bool {
        let previousFocusSession = focusSessionSnapshot
        recordReconcileEvent(event)
        return focusSessionSnapshot != previousFocusSession
    }

    func plannedRestoreRefresh(
        from eventPlan: RestorePlanner.EventPlan,
        snapshot: ReconcileSnapshot
    ) -> RestoreRefreshPlan? {
        let hasInteractionChange = eventPlan.interactionMonitorId != snapshot.interactionMonitorId
            || eventPlan.previousInteractionMonitorId != snapshot.previousInteractionMonitorId
        guard eventPlan.refreshRestoreIntents || hasInteractionChange else {
            return nil
        }

        return RestoreRefreshPlan(
            refreshRestoreIntents: eventPlan.refreshRestoreIntents,
            interactionMonitorId: eventPlan.interactionMonitorId,
            previousInteractionMonitorId: eventPlan.previousInteractionMonitorId
        )
    }
}

extension ActionPlan {
    // A plan that only records changed managed-replacement metadata (for example a window title)
    // and leaves placement and restore intent untouched. Terminals animate titles many times per
    // second, so these saves take the long trailing delay instead of rewriting runtime state.
    var isManagedReplacementMetadataOnly: Bool {
        lifecyclePhase == nil
            && restoreIntent == nil
            && focusSession == nil
            && viewport == nil
            && restoreRefresh == nil
            && topologyTransition == nil
            && persistedHydration == nil
            && notes.count == 1
            && notes[0] == "managed_replacement_metadata_changed"
    }
}
