// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    @discardableResult
    func recordReconcileEvent(_ event: WMEvent, preMutate: () -> Void = {}) -> ReconcileTxn {
        if case let .viewportForgotten(workspaceIds, _) = event {
            removeAnimationMotions(for: workspaceIds)
        }
        let previousFocus = focusSessionSnapshot
        let preservesPlacement = metadataChangePreservesPlacement(event)
        let titleOnly = metadataChangeIsTitleOnly(event)
        let viewportWorkspaceId = viewportWorkspaceId(for: event)
        let previousViewport = viewportWorkspaceId.flatMap { recordedViewportStates[$0] }
        let txn = commitWorldEvent(
            event,
            monitors: monitors,
            preMutate: preMutate,
            resolvePlan: { plan, token, snapshot in
                let plan = self.resolvedRestorePlan(plan, for: token, event: event, snapshot: snapshot)
                return self.applyActionPlan(plan, to: token)
            }
        )
        if case let .workspaceAssigned(token, _, destination, _, _) = event,
           entry(for: token)?.target.hostedMetadata?.role == .main
        {
            onHostedFamilyWorkspaceChanged?(token, destination)
        }
        if txn.plan.mutatesRuntimeState || eventRequiresRuntimeInvalidation(event) {
            let placementPreserved = preservesPlacement
                && txn.plan.persistedHydration == nil
                && txn.plan.restoreRefresh == nil
            noteInvalidation(
                for: event,
                preservesPlacement: placementPreserved,
                titleOnly: titleOnly && placementPreserved
            )
        }
        noteAuxiliaryFocusInvalidationIfNeeded(for: event, previousFocus: previousFocus, plan: txn.plan)
        noteLastNonOwnedFocusOwner()
        if let viewportWorkspaceId {
            noteViewportInvalidationIfNeeded(
                for: viewportWorkspaceId,
                previousViewport: previousViewport,
                pendingOffsetAnimation: viewportEventState(for: event)?.hasPendingOffsetAnimation == true
            )
            if let eventState = viewportEventState(for: event) {
                animationDriver.reconcileViewportCommit(
                    workspaceId: viewportWorkspaceId,
                    previous: previousViewport,
                    next: recordedViewportStates[viewportWorkspaceId] ?? eventState,
                    transition: eventState.offsetTransition
                )
            }
        }
        return txn
    }

    private func noteLastNonOwnedFocusOwner() {
        let owner = focusSessionSnapshot.nativeFocusOwner
        switch owner {
        case let .managed(token):
            guard token.pid != getpid() else { return }
        case let .external(identity):
            guard let pid = identity.pid, pid != getpid() else { return }
        case .ownedSurface,
             .none:
            return
        }
        lastNonOwnedFocusOwner = owner
    }

    private func resolvedRestorePlan(
        _ plan: ActionPlan,
        for token: WindowToken?,
        event: WMEvent,
        snapshot: ReconcileSnapshot
    ) -> ActionPlan {
        var plan = plan
        let restoreEventPlan = RestorePlanner().planEvent(
            .init(
                event: event,
                snapshot: snapshot,
                monitors: monitors
            )
        )
        if let restoreRefresh = plannedRestoreRefresh(
            from: restoreEventPlan,
            snapshot: snapshot
        ) {
            plan.restoreRefresh = restoreRefresh
        }
        if let token, let persistedHydration = plannedPersistedHydrationMutation(for: token) {
            plan = mergePersistedHydration(
                persistedHydration,
                into: plan,
                existingEntry: windowQueries.entry(for: token)
            )
        }
        if !restoreEventPlan.notes.isEmpty {
            plan.notes.append(contentsOf: restoreEventPlan.notes)
        }
        return plan
    }
}
