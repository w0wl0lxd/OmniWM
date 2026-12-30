// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension AXEventHandler {
    private struct ManagedActivationRequest {
        let source: ActivationEventSource
        let confirmRequest: Bool?
        let origin: ActivationCallOrigin
        let activeRequestId: UInt64?
        let bindCurrentPidRequest: Bool
        let callbackGeneration: UInt64?
    }

    private struct ManagedActivationObservation {
        let entry: WindowState
        let isWorkspaceActive: Bool
        let monitorId: Monitor.ID?
        let shouldActivateWorkspace: Bool
        let isRetriedAuthoritativeSystemModalFocus: Bool
        let activeRequest: ManagedFocusRequest?
        let shouldConfirmRequest: Bool
        let source: ActivationEventSource
        let focusObservation: EchoClassification
    }

    func handleManagedAppActivation(
        entry: WindowState,
        isWorkspaceActive: Bool,
        appFullscreen: Bool,
        source: ActivationEventSource = .focusedWindowChanged,
        confirmRequest: Bool? = nil,
        origin: ActivationCallOrigin = .external,
        activeRequestId: UInt64? = nil,
        bindCurrentPidRequest: Bool = true,
        callbackGeneration: UInt64? = nil,
        observationGeneration: UInt64? = nil
    ) {
        guard let controller else { return }
        let request = ManagedActivationRequest(
            source: source,
            confirmRequest: confirmRequest,
            origin: origin,
            activeRequestId: activeRequestId,
            bindCurrentPidRequest: bindCurrentPidRequest,
            callbackGeneration: callbackGeneration
        )
        guard let observation = prepareManagedActivation(
            entry: entry,
            isWorkspaceActive: isWorkspaceActive,
            appFullscreen: appFullscreen,
            request: request,
            controller: controller
        ) else { return }
        var confirmedManagedRequest: ManagedFocusRequest?
        guard applyManagedActivationFocus(
            observation,
            controller: controller,
            trace: FocusPipelineTrace.activation(
                source: source,
                origin: origin,
                observationGeneration: observationGeneration
            ),
            confirmedRequest: &confirmedManagedRequest
        ) else { return }

        applyManagedActivationOrdering(observation, controller: controller)
        let preferredMouseFrame = activateManagedLayoutTarget(observation, controller: controller)
        finishManagedActivation(
            observation,
            controller: controller,
            preferredMouseFrame: preferredMouseFrame,
            confirmedRequest: confirmedManagedRequest
        )
    }

    private func prepareManagedActivation(
        entry: WindowState,
        isWorkspaceActive: Bool,
        appFullscreen: Bool,
        request: ManagedActivationRequest,
        controller: WMController
    ) -> ManagedActivationObservation? {
        WindowAdmissionTrace.record(
            .init(
                action: .managedFocusObserved,
                pid: entry.pid,
                windowId: entry.windowId,
                bundleId: entry.managedReplacementMetadata?.bundleId,
                reason: String(describing: request.source),
                callbackGeneration: request.callbackGeneration,
                axRef: entry.axRef
            )
        )
        if appFullscreen {
            suspendManagedWindowForNativeFullscreen(entry)
            return nil
        }

        let restoredFromNativeFullscreen = restoreManagedWindowFromNativeFullscreen(entry)
        if restoredFromNativeFullscreen,
           controller.reconcileScratchpadMemberAfterNativeFullscreenExit(entry.token)
        {
            return nil
        }
        return observeManagedActivation(
            entry: controller.workspaceManager.entry(for: entry.token) ?? entry,
            isWorkspaceActive: isWorkspaceActive,
            request: request,
            controller: controller
        )
    }

    private func observeManagedActivation(
        entry: WindowState,
        isWorkspaceActive: Bool,
        request: ManagedActivationRequest,
        controller: WMController
    ) -> ManagedActivationObservation {
        let monitorId = controller.workspaceManager.monitorId(for: entry.workspaceId)
        let shouldActivateWorkspace = !isWorkspaceActive && !controller.isTransferringWindow
        let isRetriedAuthoritativeSystemModalFocus = request.source.isAuthoritative
            && request.origin == .retry
            && controller.workspaceManager.systemModalFocusToken == entry.token
        let activeRequest: ManagedFocusRequest?
        if let activeRequestId = request.activeRequestId {
            activeRequest = controller.intentLedger.activeManagedRequest(requestId: activeRequestId)
        } else if request.bindCurrentPidRequest {
            activeRequest = controller.intentLedger.activeManagedRequest(for: entry.pid)
        } else {
            activeRequest = nil
        }
        let shouldConfirmRequest = request.confirmRequest ?? true
        let focusObservation = controller.intentLedger.classifyFocusObservation(token: entry.token)
        return ManagedActivationObservation(
            entry: entry,
            isWorkspaceActive: isWorkspaceActive,
            monitorId: monitorId,
            shouldActivateWorkspace: shouldActivateWorkspace,
            isRetriedAuthoritativeSystemModalFocus: isRetriedAuthoritativeSystemModalFocus,
            activeRequest: activeRequest,
            shouldConfirmRequest: shouldConfirmRequest,
            source: request.source,
            focusObservation: focusObservation
        )
    }

    private func applyManagedActivationFocus(
        _ observation: ManagedActivationObservation,
        controller: WMController,
        trace: FocusPipelineTrace.Activation?,
        confirmedRequest: inout ManagedFocusRequest?
    ) -> Bool {
        let entry = observation.entry
        guard observation.shouldConfirmRequest else {
            _ = controller.workspaceManager.setManagedFocus(
                entry.token,
                in: entry.workspaceId,
                onMonitor: observation.monitorId,
                trace: trace
            )
            return true
        }
        if let request = observation.activeRequest {
            if request.token != entry.token {
                return false
            }
            if !controller.workspaceManager.pendingManagedFocusMatches(
                token: entry.token,
                workspaceId: entry.workspaceId,
                requestId: request.requestId
            ) {
                _ = controller.cancelManagedFocusRequest(request)
                return false
            }
        }
        let confirmationRequestId = observation.activeRequest?.requestId
        guard controller.workspaceManager.canConfirmManagedFocus(
            entry.token,
            in: entry.workspaceId,
            requestId: confirmationRequestId
        ) else { return false }
        let changed = controller.workspaceManager.confirmManagedFocus(
            entry.token,
            in: entry.workspaceId,
            onMonitor: observation.monitorId,
            activateWorkspaceOnMonitor: observation.shouldActivateWorkspace,
            requestId: confirmationRequestId,
            trace: trace
        )
        confirmedRequest = confirmManagedActivationRequest(observation, controller: controller)
        if changed, controller.settings.scratchpadAutoHideUntracked {
            autoHideScratchpad(after: observation, controller: controller)
        }
        recordNiriCreateFocusTrace(
            .init(kind: .focusConfirmed(
                token: entry.token,
                workspaceId: entry.workspaceId,
                source: observation.source
            ))
        )
        completeAppTerminationFocusRecoveryIfNeeded(entry.token)
        return true
    }

    private func confirmManagedActivationRequest(
        _ observation: ManagedActivationObservation,
        controller: WMController
    ) -> ManagedFocusRequest? {
        guard let activeRequest = observation.activeRequest else { return nil }
        if activeRequest.token == observation.entry.token {
            return controller.intentLedger.confirmManagedRequest(
                token: observation.entry.token,
                source: observation.source
            )
        }
        _ = controller.cancelManagedFocusRequest(activeRequest)
        return nil
    }

    private func applyManagedActivationOrdering(
        _ observation: ManagedActivationObservation,
        controller: WMController
    ) {
        guard observation.isRetriedAuthoritativeSystemModalFocus,
              frontmostApplicationPIDProvider() == observation.entry.pid,
              controller.workspaceManager.nativeManagedFocusToken == observation.entry.token
        else { return }
        switch observation.focusObservation {
        case let .echoOf(intent),
             let .lateEcho(intent):
            guard controller.shouldRaiseManagedFocus(intent.origin, entry: observation.entry) else { return }
        case .external:
            break
        }
        controller.performWindowOrdering(windowId: observation.entry.windowId)
    }

    private func activateManagedLayoutTarget(
        _ observation: ManagedActivationObservation,
        controller: WMController
    ) -> CGRect? {
        let entry = observation.entry
        switch controller.workspaceManager.activeLayoutKind(for: entry.workspaceId) {
        case .dwindle:
            guard let engine = controller.dwindleEngine else { return nil }
            _ = controller.dwindleLayoutHandler.activateWindow(
                entry.token,
                in: entry.workspaceId,
                layoutRefresh: observation.isWorkspaceActive,
                focusAfterLayout: false
            )
            return engine.contentFrame(for: entry.token, in: entry.workspaceId)
                ?? engine.findNode(for: entry.token, in: entry.workspaceId)?.cachedFrame
        case .niri:
            return activateManagedNiriTarget(observation, controller: controller)
        }
    }

    private struct ManagedNiriActivationContext {
        let nodeId: NodeId
        let preferredFrame: CGRect?
        let monitorFrame: CGRect
    }

    private struct ManagedNiriActivationPlan {
        var options: NodeActivationOptions
        let echoOrigin: ManagedFocusOrigin?
        let preserveReplacementViewport: Bool
    }

    private func activateManagedNiriTarget(
        _ observation: ManagedActivationObservation,
        controller: WMController
    ) -> CGRect? {
        let entry = observation.entry
        let wsId = entry.workspaceId
        guard let engine = controller.niriEngine,
              let node = engine.findNode(for: entry.token, in: wsId),
              let monitor = controller.workspaceManager.monitor(for: wsId)
        else { return nil }
        let preferredFrame = node.renderedFrame ?? node.frame
        var state = controller.workspaceManager.niriViewportState(for: wsId)
        var plan = managedNiriActivationPlan(
            for: observation,
            context: ManagedNiriActivationContext(
                nodeId: node.id,
                preferredFrame: preferredFrame,
                monitorFrame: monitor.frame
            ),
            state: state,
            engine: engine,
            controller: controller
        )
        let previousState = state
        let previousActiveTileIdx = engine.column(of: node)?.activeTileIdx
        controller.workspaceManager.withEngineMutationScope {
            controller.niriLayoutHandler.prepareNodeActivation(node, in: wsId, state: &state, options: plan.options)
        }
        let isAlreadyLaidOut = plan.echoOrigin != nil && !plan.preserveReplacementViewport && preferredFrame != nil
            && state == previousState && !state.hasPendingOffsetAnimation
            && engine.column(of: node)?.activeTileIdx == previousActiveTileIdx
        if isAlreadyLaidOut {
            plan.options.layoutRefresh = false
        }
        controller.niriLayoutHandler.completeNodeActivation(node, in: wsId, state: state, options: plan.options)
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: wsId,
                viewportState: state,
                rememberedFocusToken: nil,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
        if plan.preserveReplacementViewport {
            completeManagedReplacementFocusTransactionIfNeeded(token: entry.token, workspaceId: wsId)
        }
        return preferredFrame
    }

    private func managedNiriActivationPlan(
        for observation: ManagedActivationObservation,
        context: ManagedNiriActivationContext,
        state: ViewportState,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> ManagedNiriActivationPlan {
        let entry = observation.entry
        let wsId = entry.workspaceId
        let echoOrigin = echoFocusOrigin(of: observation)
        let preservesEchoViewport = echoOrigin.map { origin in
            origin.preservesViewportOnActivation
                || (state.hasExplicitAlignment && state.selectedNodeId == context.nodeId)
                || (origin.preservesVisibleViewportOnSwipeHandoffActivation
                    && isFullyVisible(context.preferredFrame, on: wsId, controller: controller))
        } ?? false
        let preserveViewport = controller.workspaceManager.animationDriver.hasUserMotion(in: wsId)
            || preservesEchoViewport
            || preservesAppTerminationRecoveryViewport(
                for: entry.token, frame: context.preferredFrame, in: context.monitorFrame
            )
        let clickFocusWithoutScrolling = controller.settings.focus.clickFocusWithoutScrolling
            && hasRecentMouseFocusIntent(for: entry.token)
            && engine.effectiveSettings(in: wsId).centerFocusedColumn != .always
        let preserveReplacementViewport = isProtectedManagedReplacementFocus(
            token: entry.token,
            workspaceId: wsId
        )
        let defersClickScroll = !clickFocusWithoutScrolling
            && controller.mouseEventHandler.deferClickScrollIfPressed(on: entry.token)
        let options = managedActivationOptions(
            isWorkspaceActive: observation.isWorkspaceActive,
            preserveViewport: preserveViewport,
            preserveReplacementViewport: preserveReplacementViewport || defersClickScroll,
            clickFocusWithoutScrolling: clickFocusWithoutScrolling
        )
        return ManagedNiriActivationPlan(
            options: options,
            echoOrigin: echoOrigin,
            preserveReplacementViewport: preserveReplacementViewport
        )
    }

    private func echoFocusOrigin(of observation: ManagedActivationObservation) -> ManagedFocusOrigin? {
        switch observation.focusObservation {
        case let .echoOf(intent),
             let .lateEcho(intent):
            intent.origin
        case .external: nil
        }
    }

    private func isFullyVisible(
        _ frame: CGRect?,
        on workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) -> Bool {
        guard let frame, !frame.isEmpty,
              let monitor = controller.workspaceManager.monitor(for: workspaceId)
        else { return false }
        return monitor.frame.insetBy(dx: -0.5, dy: -0.5).contains(frame)
    }

    private func managedActivationOptions(
        isWorkspaceActive: Bool,
        preserveViewport: Bool,
        preserveReplacementViewport: Bool,
        clickFocusWithoutScrolling: Bool
    ) -> NodeActivationOptions {
        if preserveReplacementViewport {
            return .init(
                ensureVisible: false,
                preserveViewportAnchor: true,
                layoutRefresh: isWorkspaceActive,
                axFocus: false,
                startAnimation: false
            )
        }
        if preserveViewport {
            return .init(
                ensureVisible: false,
                preserveViewportAnchor: true,
                layoutRefresh: false,
                axFocus: false,
                startAnimation: false
            )
        }
        if clickFocusWithoutScrolling {
            return .init(
                ensureVisible: false,
                layoutRefresh: false,
                axFocus: false,
                startAnimation: false,
                clickFocusWithoutScrolling: true
            )
        }
        return .init(layoutRefresh: isWorkspaceActive, axFocus: false)
    }

    private func finishManagedActivation(
        _ observation: ManagedActivationObservation,
        controller: WMController,
        preferredMouseFrame: CGRect?,
        confirmedRequest: ManagedFocusRequest?
    ) {
        let entry = observation.entry
        controller.surfaceReconciler.noteRestackOccurred()
        if observation.shouldActivateWorkspace, observation.shouldConfirmRequest {
            controller.syncMonitorsToNiriEngine()
            controller.layoutRefreshController.commitWorkspaceTransition(reason: .appActivationTransition)
        }
        if observation.shouldConfirmRequest,
           controller.moveMouseToFocusedWindowEnabled,
           !suppressesMouseWarp(for: entry.token),
           controller.intentLedger.allowsMouseToFocusedWarp(for: entry.token),
           controller.workspaceManager.nativeManagedFocusToken == entry.token
        {
            if entry.mode == .tiling, controller.niriLayoutHandler.hasScrollAnimation(for: entry.workspaceId) {
                controller.deferredNiriFocusWarp = (entry.token, entry.workspaceId)
            } else {
                controller.moveMouseToWindow(entry.token, preferredFrame: preferredMouseFrame)
            }
        }
        let stacking = controller.scratchpadStacking
        stacking.noteScratchpadStackingAppActivation(pid: entry.pid, source: observation.source)
        if let confirmedRequest {
            stacking.continueScratchpadStacking(after: confirmedRequest)
        }
    }

    private func autoHideScratchpad(
        after observation: borrowing ManagedActivationObservation,
        controller: WMController
    ) {
        let manager = controller.workspaceManager
        guard let index = manager.revealedScratchpadIndex() else { return }
        if !observation.isWorkspaceActive, !observation.shouldActivateWorkspace { return }
        let token = observation.entry.token
        guard manager.nativeManagedFocusToken == token, manager.systemModalFocusToken != token,
              !manager.isScratchpadToken(token), observation.entry.target.hostedMetadata?.role.parent == nil
        else { return }

        if case let .echoOf(intent) = observation.focusObservation {
            guard !intent.isFocusRestoration, !intent.origin.preservesViewportOnActivation else { return }
        }
        guard let monitor = manager.monitor(for: observation.entry.workspaceId) else { return }
        controller.parkRevealedScratchpad(controller.scratchpadEntries(in: index), on: monitor)
    }
}
