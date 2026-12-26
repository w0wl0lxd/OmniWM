// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension WMController {
    @discardableResult
    func focusWindow(
        _ token: WindowToken,
        origin: ManagedFocusOrigin = .keyboardOrProgrammatic,
        raisesWindow: Bool = true,
        defersRetryRaise: Bool = false,
        requiresWorkerRaise: Bool = false,
        gestureLandingOrientation: Monitor.Orientation? = nil,
        queuesCoveredFocus: Bool = false,
        requiresAppliedFocus: Bool = false,
        isFocusRestoration: Bool = false,
        ignoresFocusFollowsMouseWorkspaceAnimation: Bool = false
    ) -> ManagedFocusRequest? {
        let token = workspaceManager.entry(for: token)?.target.hostedMetadata == nil
            ? token : shellAppWindowManager.activeSheet(for: token) ?? token
        guard let entry = focusableEntry(
            for: token, origin: origin, isFocusRestoration: isFocusRestoration,
            ignoresFocusFollowsMouseWorkspaceAnimation: ignoresFocusFollowsMouseWorkspaceAnimation
        ) else { return nil }
        let active = intentLedger.activeManagedRequest
        if origin == .focusFollowsMouse, let active, isPendingHover(active, for: entry) {
            return active
        }
        let handoff = prepareFocusHandoff(for: token, activeRequest: active)
        let isSameAppFocus = (defersRetryRaise || gestureLandingOrientation != nil)
            && (handoff.preferredSourceToken ?? workspaceManager.renderableFocusToken)?.pid == token.pid
        let needsWorkerRaise = if !raisesWindow, !requiresWorkerRaise, let gestureLandingOrientation {
            !isSameAppFocus || (gestureLandingOrientation == .horizontal && entry.hiddenState?.offscreenSide != nil)
        } else {
            !raisesWindow && requiresWorkerRaise
        }
        let request = publishManagedFocusRequest(
            entry, origin: origin, defersRetryRaise: defersRetryRaise,
            requiresWorkerRaise: needsWorkerRaise, isFocusRestoration: isFocusRestoration
        )

        let allowsRaise = shouldRaiseManagedFocus(request.origin, entry: entry, request: request)
        let applied = applyManagedFocusRequest(
            request,
            entry: entry,
            validatesPointer: false,
            allowsRaise: allowsRaise,
            preferredSameAppSourceToken: handoff.preferredSourceToken,
            raisesWindow: raisesWindow,
            queuesCoveredFocus: queuesCoveredFocus
        )
        settleFocusHandoff(handoff, request: request, applied: applied)
        if requiresAppliedFocus, !applied {
            cancelManagedFocusRequest(request)
            return nil
        }
        if applied, allowsRaise, needsWorkerRaise || (defersRetryRaise && isSameAppFocus) {
            dispatchRetryRaise(for: request, refronting: false)
        }
        guard entry.axRef != nil else { return request }
        scheduleFocusedWindowProbe(for: request)
        return request
    }

    private func scheduleFocusedWindowProbe(for request: ManagedFocusRequest) {
        windowFocusOperations.afterSubmittedFocus { [weak self] in
            guard let self,
                  let liveRequest = intentLedger.activeManagedRequest(requestId: request.requestId),
                  liveRequest.phase == .awaitingConfirmation
            else { return }
            axEventHandler.probeFocusedWindowAfterFronting(
                expectedToken: liveRequest.token,
                workspaceId: liveRequest.workspaceId
            )
        }
    }

    // A workspace switch lands while its slide renders, so the main actor only queues the
    // focus. The app's own worker raises the window, even one that is still parked.
    @discardableResult
    func focusWorkspaceHandoffTarget(
        _ token: WindowToken,
        origin: ManagedFocusOrigin,
        requiresAppliedFocus: Bool = false
    ) -> ManagedFocusRequest? {
        focusWindow(
            token, origin: origin, raisesWindow: false, defersRetryRaise: true,
            requiresWorkerRaise: true, requiresAppliedFocus: requiresAppliedFocus, isFocusRestoration: true
        )
    }

    func focusWindowAfterLayout(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> LayoutRefreshController.PostLayoutAction {
        { [weak self] in
            guard let self,
                  activeWorkspace()?.id == workspaceId,
                  workspaceManager.entry(for: token)?.workspaceId == workspaceId
            else { return }
            focusWindow(token, raisesWindow: false, requiresWorkerRaise: true)
        }
    }

    private func deferInactiveDwindleGroupFocus(
        _ entry: WindowState,
        origin: ManagedFocusOrigin,
        isFocusRestoration: Bool
    ) -> Bool {
        let workspaceId = entry.workspaceId
        guard entry.mode == .tiling,
              entry.layoutReason == .standard,
              workspaceManager.activeLayoutKind(for: workspaceId) == .dwindle,
              let monitorId = workspaceManager.monitorId(for: workspaceId),
              workspaceManager.activeWorkspace(on: monitorId)?.id == workspaceId,
              let snapshot = dwindleEngine?.tileSnapshot(for: entry.token, in: workspaceId),
              snapshot.members.count > 1,
              snapshot.activeToken != entry.token
        else {
            return false
        }

        if let activeRequest = intentLedger.activeManagedRequest {
            _ = cancelManagedFocusRequest(activeRequest)
        }
        return dwindleLayoutHandler.activateWindow(
            entry.token,
            in: workspaceId,
            origin: origin,
            isFocusRestoration: isFocusRestoration
        ) == .activated
    }

    func focusWindow(_ handle: WindowHandle) {
        focusWindow(handle.id)
    }

    private func focusableEntry(
        for token: WindowToken, origin: ManagedFocusOrigin, isFocusRestoration: Bool,
        ignoresFocusFollowsMouseWorkspaceAnimation: Bool
    ) -> WindowState? {
        guard origin != .focusFollowsMouse || focusFollowsMouseEnabled else { return nil }
        if origin == .focusFollowsMouse,
           mouseEventHandler.hasLatestFocusFollowsMouseSample,
           mouseEventHandler.latestFocusFollowsMouseToken(
               ignoresWorkspaceAnimation: ignoresFocusFollowsMouseWorkspaceAnimation
           ) != token
        {
            return nil
        }
        guard let entry = workspaceManager.entry(for: token) else { return nil }
        guard !isLockScreenActive else { return nil }
        if hasStartedServices {
            guard !isFrontmostAppLockScreen() else { return nil }
        }
        if isManagedWindowSuppressedByMacOS(token) {
            return nil
        }
        if isManagedWindowSuspendedForNativeFullscreen(token) {
            if workspaceManager.showsNativeFullscreenPlaceholder(for: token) {
                selectOrDeferNativeFullscreenPlaceholder(entry)
            }
            return nil
        }
        if deferInactiveDwindleGroupFocus(entry, origin: origin, isFocusRestoration: isFocusRestoration) {
            return nil
        }

        return entry
    }

    private func isPendingHover(_ request: ManagedFocusRequest, for entry: borrowing WindowState) -> Bool {
        guard request.origin == .focusFollowsMouse, request.phase == .awaitingConfirmation,
              request.token == entry.token, request.workspaceId == entry.workspaceId,
              !settings.focus.raiseOnMouseFocusUntracked, workspaceManager.renderableFocusToken?.pid == entry.pid
        else { return false }
        return workspaceManager.pendingManagedFocusMatches(
            token: entry.token, workspaceId: entry.workspaceId, requestId: request.requestId
        )
    }

    private func prepareFocusHandoff(
        for token: WindowToken,
        activeRequest: ManagedFocusRequest?
    ) -> FocusHandoffSelection {
        var promotedHandoffSourceToken: WindowToken?
        var supersededHandoff: (request: ManagedFocusRequest, sourceToken: WindowToken)?
        var preferredSameAppSourceToken: WindowToken?
        if let activeRequest {
            switch activeRequest.phase {
            case let .awaitingSameAppActivation(sourceToken, _):
                if activeRequest.token == token {
                    promotedHandoffSourceToken = sourceToken
                } else if let canceledRequest = cancelManagedFocusRequest(activeRequest) {
                    supersededHandoff = (canceledRequest, sourceToken)
                }
            case .awaitingConfirmation:
                if activeRequest.token != token, activeRequest.token.pid == token.pid {
                    preferredSameAppSourceToken = activeRequest.token
                }
            }
        }
        return FocusHandoffSelection(
            promotedSourceToken: promotedHandoffSourceToken,
            superseded: supersededHandoff,
            preferredSourceToken: preferredSameAppSourceToken
        )
    }

    private func publishManagedFocusRequest(
        _ entry: WindowState,
        origin: ManagedFocusOrigin,
        defersRetryRaise: Bool,
        requiresWorkerRaise: Bool,
        isFocusRestoration: Bool
    ) -> ManagedFocusRequest {
        let previousRequestId = intentLedger.activeManagedRequest?.requestId
        let request = intentLedger.beginManagedRequest(
            token: entry.token,
            workspaceId: entry.workspaceId,
            origin: origin,
            isFocusRestoration: isFocusRestoration
        )
        if defersRetryRaise || requiresWorkerRaise {
            intentLedger.enableDeferredRetryRaise(
                for: request, required: requiresWorkerRaise,
                replacesFronting: requiresWorkerRaise && defersRetryRaise
            )
        }
        if let previousRequestId {
            scratchpadStacking.abortScratchpadStacking(matching: previousRequestId)
        }
        _ = workspaceManager.beginManagedFocusRequest(
            request.token,
            in: request.workspaceId,
            onMonitor: workspaceManager.monitorId(for: request.workspaceId),
            requestId: request.requestId
        )
        recordNiriCreateFocusTrace(
            .pendingFocusStarted(
                requestId: request.requestId,
                token: request.token,
                workspaceId: request.workspaceId
            )
        )
        if origin.allowsMouseToFocusedWarp {
            mouseEventHandler.recordKeyboardFocusPointerAnchor()
        }

        return request
    }

    private func settleFocusHandoff(_ handoff: FocusHandoffSelection, request: ManagedFocusRequest, applied: Bool) {
        if let promotedHandoffSourceToken = handoff.promotedSourceToken,
           !request.origin.allowsSameAppHandoff,
           !applied
        {
            cancelManagedFocusRequestAndRestoreSource(
                request,
                sourceToken: promotedHandoffSourceToken
            )
        }
        let replacementIsStaged: Bool
        if case .some(.awaitingSameAppActivation) = intentLedger.activeManagedRequest(
            requestId: request.requestId
        )?.phase {
            replacementIsStaged = true
        } else {
            replacementIsStaged = false
        }
        if let supersededHandoff = handoff.superseded, !applied, !replacementIsStaged {
            cancelManagedFocusRequest(request)
            restoreSameAppFocusSource(
                supersededHandoff.sourceToken,
                canceledRequest: supersededHandoff.request
            )
        }
    }

    private struct FocusHandoffSelection {
        let promotedSourceToken: WindowToken?
        let superseded: (request: ManagedFocusRequest, sourceToken: WindowToken)?
        let preferredSourceToken: WindowToken?
    }
}
