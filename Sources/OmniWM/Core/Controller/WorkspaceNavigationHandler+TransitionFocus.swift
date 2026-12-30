// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

extension WorkspaceNavigationHandler {
    private struct WorkspaceTransitionFocusHandoff {
        let focusToken: WindowToken?
        let shouldClearManagedFocus: Bool
    }

    private struct TransitionHandoffContext {
        let handoff: WorkspaceTransitionFocusHandoff
        let targetWorkspaceId: WorkspaceDescriptor.ID
        let focusGeneration: UInt64
        let startScrollAnimation: Bool
    }

    private func resolveWorkspaceTransitionFocusHandoff(
        for workspaceId: WorkspaceDescriptor.ID
    ) -> WorkspaceTransitionFocusHandoff {
        guard let controller else {
            return WorkspaceTransitionFocusHandoff(
                focusToken: nil,
                shouldClearManagedFocus: false
            )
        }
        let focusToken = controller.resolveAndSetWorkspaceFocusToken(for: workspaceId)
        let shouldClearManagedFocus = focusToken == nil && canReleaseManagedFocus(in: workspaceId)
        return WorkspaceTransitionFocusHandoff(
            focusToken: focusToken,
            shouldClearManagedFocus: shouldClearManagedFocus
        )
    }

    func canReleaseManagedFocus(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let manager = controller?.workspaceManager,
              !manager.hasPendingNativeFullscreenTransition(in: workspaceId)
        else { return false }
        return !manager.entries(in: workspaceId).contains {
            $0.layoutReason != .standard && !manager.isWindowSuppressedByMacOS($0.token)
        }
    }

    func clearManagedFocusAfterEmptyWorkspaceSwitch() {
        guard let controller else { return }
        let canceledRequest = controller.intentLedger.cancelManagedRequest()
        if let canceledRequest {
            _ = controller.workspaceManager.cancelManagedFocusRequest(
                matching: canceledRequest.token,
                workspaceId: canceledRequest.workspaceId,
                requestId: canceledRequest.requestId
            )
            controller.scratchpadStacking.abortScratchpadStacking(matching: canceledRequest.requestId)
            controller.intentLedger.discardPendingFocus(canceledRequest.token)
        }
        if let selected = controller.workspaceManager.selectedManagedToken,
           controller.workspaceManager.isOnHiddenWorkspace(selected),
           let hiddenWorkspaceId = controller.workspaceManager.workspace(for: selected)
        {
            controller.workspaceManager.clearWorkspaceFocus(in: hiddenWorkspaceId)
        }
        _ = controller.workspaceManager.clearNativeFocusOwner()
        controller.windowFocusOperations.activateApp(getpid())
    }

    func commitWorkspaceTransitionFocusHandoff(
        targetWorkspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor?,
        startScrollAnimation: Bool,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = [],
        placementSubmitted: LayoutRefreshController.PostLayoutAction? = nil,
        placementInvalidated: LayoutRefreshController.PostLayoutAction? = nil,
        tracePreview: WorkspacePostLayoutTrace.Preview? = nil,
        keyboardFlight: ObjectIdentifier? = nil
    ) {
        guard let controller else { return }
        let handoff = resolveWorkspaceTransitionFocusHandoff(for: targetWorkspaceId)
        if let monitor {
            controller.layoutRefreshController.stopScrollAnimation(for: monitor.displayId)
        }
        let focusGeneration = controller.intentLedger.focusIssuanceGeneration
        let focusEpochSeq = controller.workspaceManager.worldSeq
        let placedFocusOrigin: ManagedFocusOrigin = focusOrigin == .keyboardOrProgrammatic
            ? .workspaceSwipeHandoff : focusOrigin
        let handoffContext = TransitionHandoffContext(
            handoff: handoff,
            targetWorkspaceId: targetWorkspaceId,
            focusGeneration: focusGeneration,
            startScrollAnimation: startScrollAnimation
        )
        let handoffAction: @MainActor (ManagedFocusOrigin) -> Void = { [weak self, weak controller] focusOrigin in
            guard let controller else { return }
            Self.performWorkspaceTransitionFocusHandoff(
                handoffContext, focusOrigin: focusOrigin, controller: controller, handler: self
            )
        }
        let invalidated: LayoutRefreshController.PostLayoutAction = { [weak controller] in
            placementInvalidated?()
            guard let controller,
                  controller.intentLedger.focusIssuanceGeneration == focusGeneration,
                  controller.workspaceManager.isSeqEpochCurrent(focusEpochSeq, domains: .focus)
            else { return }
            WorkspacePostLayoutTrace.recordFallback()
            handoffAction(focusOrigin)
        }
        let invalidatedAction = traceWorkspaceInvalidation(
            consume invalidated, destination: targetWorkspaceId, target: handoff.focusToken,
            preview: tracePreview, hasPlacementCallback: placementInvalidated != nil
        )
        let keyboardFocusTarget = RefreshPostLayoutAction.KeyboardFocusTarget(
            workspaceId: targetWorkspaceId, token: handoff.focusToken, monitorId: monitor?.id,
            flight: startScrollAnimation || placementSubmitted == nil ? nil : keyboardFlight,
            focusIntent: controller.intentLedger.newestFocusIntentId(), origin: placedFocusOrigin
        )
        controller.layoutRefreshController.commitWorkspaceTransition(
            affectedWorkspaces: affectedWorkspaces,
            postLayoutGateWorkspaceIds: focusOrigin == .pointerSelection ? [targetWorkspaceId] : nil,
            postLayout: workspacePlacementAction(
                { handoffAction(placedFocusOrigin) }, placementSubmitted, keyboardFocusTarget: keyboardFocusTarget
            ),
            postLayoutInvalidated: invalidatedAction,
            keyboardFocusTarget: keyboardFocusTarget
        )
    }

    @inline(__always)
    private static func performWorkspaceTransitionFocusHandoff(
        _ context: TransitionHandoffContext,
        focusOrigin: ManagedFocusOrigin,
        controller: WMController,
        handler: WorkspaceNavigationHandler?
    ) {
        if focusOrigin == .pointerSelection {
            guard controller.activeWorkspace()?.id == context.targetWorkspaceId,
                  controller.intentLedger.focusIssuanceGeneration == context.focusGeneration
            else { return }
        }
        if let focusToken = context.handoff.focusToken {
            controller.focusWorkspaceHandoffTarget(focusToken, origin: focusOrigin)
        } else if context.handoff.shouldClearManagedFocus {
            handler?.clearManagedFocusAfterEmptyWorkspaceSwitch()
        }
        if context.startScrollAnimation {
            controller.layoutRefreshController.startScrollAnimation(for: context.targetWorkspaceId)
        }
    }

    private func traceWorkspaceInvalidation(
        _ action: consuming @escaping LayoutRefreshController.PostLayoutAction,
        destination: WorkspaceDescriptor.ID, target: WindowToken?, preview: WorkspacePostLayoutTrace.Preview?,
        hasPlacementCallback: Bool
    ) -> LayoutRefreshController.PostLayoutAction {
        let generation = FrameEffectTraceContext.captureSessionGeneration
        guard generation != 0 else { return consume action }
        return WorkspacePostLayoutTrace.observeInvalidation(
            consume action,
            transition: .init(
                destination: destination, target: target, preview: preview, hasPlacementCallback: hasPlacementCallback
            ),
            generation: generation
        )
    }

    private func workspacePlacementAction(
        _ handoff: @escaping LayoutRefreshController.PostLayoutAction,
        _ placementSubmitted: LayoutRefreshController.PostLayoutAction?,
        keyboardFocusTarget: RefreshPostLayoutAction.KeyboardFocusTarget?
    ) -> LayoutRefreshController.PostLayoutAction? {
        if keyboardFocusTarget != nil { return placementSubmitted }
        return {
            handoff()
            placementSubmitted?()
        }
    }
}
