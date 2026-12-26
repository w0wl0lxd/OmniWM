// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension WMController {
    @discardableResult
    func dispatchRetryRaise(
        for request: ManagedFocusRequest,
        refronting: Bool,
        allowsParkedWindow: Bool = false
    ) -> Bool {
        guard let entry = workspaceManager.entry(for: request.token),
              entry.workspaceId == request.workspaceId,
              let expectedWindow = entry.axRef,
              let handle = workspaceManager.handle(for: request.token),
              !isManagedWindowSuppressedByMacOS(request.token)
        else { return false }
        guard let job = intentLedger.beginDeferredRetryRaise(for: request) else { return true }
        let handleIdentity = ObjectIdentifier(handle)
        let applied = !refronting || applyManagedFocusRequest(
            request, entry: entry, validatesPointer: true, allowsRaise: true, isRetry: true, raisesWindow: false
        )
        let completion: @MainActor @Sendable () -> Void = { [weak self] in
            self?.finishDeferredRetryRaise(
                job: job,
                expectedWindow: expectedWindow,
                handleIdentity: handleIdentity,
                refronting: refronting
            )
        }
        guard applied, !job.isCancelled else {
            completion()
            return true
        }
        let replacesFronting = intentLedger.deferredRaiseReplacesFronting(for: request)
        if windowFocusOperations.enqueueRetryRaise(
            entry.pid,
            expectedWindow,
            job,
            permitsParkedRetryRaise(for: entry, allowsParkedWindow: allowsParkedWindow || replacesFronting),
            completion
        ) { return true }
        if replacesFronting {
            raiseWithoutWorker(expectedWindow, token: request.token, job: job, completion: completion)
        } else {
            completion()
        }
        return true
    }

    // An app without an AX context has no worker. The bounded main-thread raise waits for the
    // submitted focus as a callback, so it does not block on the focus dispatcher.
    private func raiseWithoutWorker(
        _ window: AXWindowRef, token: WindowToken, job: RunLoopJob, completion: @escaping @MainActor () -> Void
    ) {
        windowFocusOperations.afterSubmittedFocus { [weak self] in
            guard let self else { return }
            if !job.isCancelled, !isManagedWindowSuppressedByMacOS(token) {
                windowFocusOperations.raiseWindow(window.element)
            }
            completion()
        }
    }

    private func finishDeferredRetryRaise(
        job: RunLoopJob,
        expectedWindow: AXWindowRef,
        handleIdentity: ObjectIdentifier,
        refronting: Bool
    ) {
        surfaceReconciler.noteRestackOccurred()
        guard let liveRequest = intentLedger.completeDeferredRetryRaise(job: job) else { return }
        guard let currentEntry = workspaceManager.entry(for: liveRequest.token),
              currentEntry.workspaceId == liveRequest.workspaceId,
              let currentAXRef = currentEntry.axRef,
              sameAXWindowIdentity(currentAXRef, expectedWindow),
              workspaceManager.handle(for: liveRequest.token).map(ObjectIdentifier.init) == handleIdentity,
              !isManagedWindowSuppressedByMacOS(liveRequest.token),
              workspaceManager.pendingManagedFocusMatches(
                  token: liveRequest.token,
                  workspaceId: liveRequest.workspaceId,
                  requestId: liveRequest.requestId
              )
        else {
            if refronting {
                axEventHandler.continueManagedFocusRequest(
                    liveRequest,
                    source: liveRequest.lastActivationSource ?? .focusedWindowChanged,
                    origin: .retry,
                    reason: .pendingFocusMismatch
                )
            }
            return
        }
        axEventHandler.handleAppActivation(
            pid: liveRequest.token.pid,
            source: liveRequest.lastActivationSource ?? .focusedWindowChanged,
            origin: .retry
        )
    }

    private func permitsParkedRetryRaise(for entry: WindowState, allowsParkedWindow: Bool) -> Bool {
        guard let hiddenState = entry.hiddenState else { return false }
        if hiddenState.workspaceInactive { return allowsParkedWindow }
        guard hiddenState.offscreenSide != nil,
              workspaceManager.activeLayoutKind(for: entry.workspaceId) == .niri,
              let monitor = workspaceManager.monitor(for: entry.workspaceId)
        else { return false }
        return allowsParkedWindow || settings.monitors.effectiveOrientation(for: monitor) == .vertical
    }

    @discardableResult
    func retryManagedFocusFronting(_ request: ManagedFocusRequest) -> Bool {
        guard let liveRequest = intentLedger.activeManagedRequest(requestId: request.requestId),
              liveRequest.token == request.token,
              let entry = workspaceManager.entry(for: liveRequest.token),
              entry.workspaceId == request.workspaceId,
              !isManagedWindowSuppressedByMacOS(liveRequest.token)
        else {
            return false
        }
        let allowsRaise = shouldRaiseManagedFocus(liveRequest.origin, entry: entry, request: liveRequest)
        if allowsRaise, entry.axRef != nil, intentLedger.defersRetryRaise(for: liveRequest) {
            return dispatchRetryRaise(for: liveRequest, refronting: true)
        }
        _ = applyManagedFocusRequest(
            liveRequest,
            entry: entry,
            validatesPointer: true,
            allowsRaise: allowsRaise,
            isRetry: true
        )
        return false
    }
}
