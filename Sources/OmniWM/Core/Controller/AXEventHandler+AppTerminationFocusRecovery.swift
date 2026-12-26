// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
extension AXEventHandler {
    @discardableResult
    func cleanupFocusStateForTerminatedApp(pid: pid_t) -> AppTerminationFocusRecoveryPayload? {
        guard let controller else { return nil }

        cleanupAdmissionStateForTerminatedApp(pid: pid)
        admissionQuarantineByWindowId = admissionQuarantineByWindowId.filter { $0.value.token.pid != pid }
        terminalFrameFailureStateByWindowId = terminalFrameFailureStateByWindowId.filter { windowId, _ in
            controller.workspaceManager.entry(forWindowId: windowId)?.pid != pid
        }
        clearManagedReplacementFocusTransactions(pid: pid, reason: "app_terminated")
        let entries = controller.workspaceManager.entries(forPid: pid)
        for entry in entries {
            clearManagedFocusState(
                matching: entry.token,
                workspaceId: controller.workspaceManager.workspace(for: entry.token) ?? entry.workspaceId
            )
        }

        if let activeRequest = controller.intentLedger.activeManagedRequest,
           activeRequest.token.pid == pid
        {
            clearManagedFocusState(
                matching: activeRequest.token,
                workspaceId: activeRequest.workspaceId
            )
        }

        var cancelledRecovery: AppTerminationFocusRecoveryPayload?
        if let open = controller.intentLedger.openAppTerminationFocusRecovery(),
           open.payload.preferredToken.pid == pid
        {
            cancelledRecovery = open.payload
            cancelAppTerminationFocusRecovery(open.intent.id)
        }

        controller.workspaceManager.clearExternalFocusIdentity(pid: pid)
        return cancelledRecovery
    }

    func replayCancelledAppTerminationFocusRecoveryIfNeeded(_ payload: AppTerminationFocusRecoveryPayload) {
        guard let controller else { return }
        switch payload.phase {
        case let .verifying(candidatePID, source, callbackGeneration):
            if !applicationIsTerminatedProvider(payload.departingToken.pid) {
                handleAppActivation(
                    pid: candidatePID,
                    source: source,
                    origin: .appTerminationProbe,
                    callbackGeneration: callbackGeneration
                )
                return
            }
            replayAppTerminationFallbackActivationIfFrontmost(candidatePID, controller: controller)

        case let .recovering(fallbackPID),
             let .retiring(fallbackPID):
            guard let fallbackPID else { return }
            replayAppTerminationFallbackActivationIfFrontmost(fallbackPID, controller: controller)
        }
    }

    private func replayAppTerminationFallbackActivationIfFrontmost(
        _ fallbackPID: pid_t,
        controller: WMController
    ) {
        guard frontmostApplicationPIDProvider() == fallbackPID else { return }
        if let activeRequest = controller.intentLedger.activeManagedRequest,
           activeRequest.token.pid != fallbackPID
        {
            return
        }
        handleAppActivation(
            pid: fallbackPID,
            source: .workspaceDidActivateApplication,
            origin: .external
        )
    }

    func handleAppTerminationFocusActivation(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        callbackGeneration: UInt64?
    ) -> Bool {
        guard origin == .external, let controller else { return false }

        if let open = controller.intentLedger.openAppTerminationFocusRecovery() {
            return handleExistingAppTerminationFocusActivation(pid: pid, open: open, controller: controller)
        }

        let phase = AppTerminationFocusRecoveryPhase.verifying(
            candidatePID: pid,
            source: source,
            callbackGeneration: callbackGeneration
        )
        guard !hasRecentMouseFocusIntent(forPID: pid),
              let payload = focusedWindowTerminationRecovery(candidatePID: pid, phase: phase, controller: controller)
              ?? closedWindowTerminationRecovery(candidatePID: pid, phase: phase, controller: controller)
        else {
            return false
        }

        let intent = controller.intentLedger.registerAppTerminationFocusRecovery(payload)
        controller.deadlineWheel.schedule(intentId: intent.id, after: .zero)
        return true
    }

    private func focusedWindowTerminationRecovery(
        candidatePID: pid_t,
        phase: AppTerminationFocusRecoveryPhase,
        controller: WMController
    ) -> AppTerminationFocusRecoveryPayload? {
        let manager = controller.workspaceManager
        guard let departingToken = manager.nativeManagedFocusToken ?? manager.activeNativeFullscreenFocusOwnerToken,
              departingToken.pid != candidatePID,
              let departingEntry = manager.entry(for: departingToken),
              isWorkspaceActive(departingEntry.workspaceId),
              let preferredToken = appTerminationFocusTarget(for: departingEntry, manager: manager),
              preferredToken.pid != candidatePID,
              controller.intentLedger.activeManagedRequest == nil,
              // Most switches leave an ordinary tile of a living app, so only a dead app may defer one.
              departingEntry.mode == .floating || isSuspendedFullscreenTile(departingToken, manager: manager)
              || applicationIsTerminatedProvider(departingToken.pid)
        else { return nil }
        return AppTerminationFocusRecoveryPayload(
            departingToken: departingToken,
            departingMode: departingEntry.mode,
            workspaceId: departingEntry.workspaceId,
            preferredToken: preferredToken,
            phase: phase
        )
    }

    // The window of a quitting app can go away before macOS activates the fallback app. Nothing owns
    // native focus then, and accepting the fallback would drop the request for the sibling window.
    private func closedWindowTerminationRecovery(
        candidatePID: pid_t,
        phase: AppTerminationFocusRecoveryPhase,
        controller: WMController
    ) -> AppTerminationFocusRecoveryPayload? {
        guard controller.workspaceManager.nativeFocusOwner == .none,
              activeWindowCloseFocusRecoveryWorkspaceId() != nil,
              let context = windowCloseFocusRecoveryContext,
              context.closedToken.pid != candidatePID,
              let preferredToken = closedWindowSuccessor(for: context, controller: controller),
              preferredToken.pid != context.closedToken.pid,
              preferredToken.pid != candidatePID,
              applicationIsTerminatedProvider(context.closedToken.pid)
        else { return nil }
        return AppTerminationFocusRecoveryPayload(
            departingToken: context.closedToken,
            departingMode: context.closedMode,
            workspaceId: context.workspaceId,
            preferredToken: preferredToken,
            phase: phase
        )
    }

    private func closedWindowSuccessor(
        for context: WindowCloseFocusRecoveryContext,
        controller: WMController
    ) -> WindowToken? {
        if let request = controller.intentLedger.activeManagedRequest,
           request.token.pid != context.closedToken.pid
        {
            return request.workspaceId == context.workspaceId ? request.token : nil
        }
        return appTerminationFocusTarget(
            mode: context.closedMode, workspaceId: context.workspaceId,
            departingPID: context.closedToken.pid, manager: controller.workspaceManager
        )
    }

    func beginAppTerminationFocusRecovery(
        pid: pid_t,
        fallbackPID: pid_t?
    ) -> (workspaceId: WorkspaceDescriptor.ID, preferredToken: WindowToken)? {
        guard let controller else { return nil }

        if let open = controller.intentLedger.openAppTerminationFocusRecovery(),
           open.payload.departingToken.pid == pid
        {
            return resumeAppTerminationFocusRecovery(open.payload, fallbackPID: fallbackPID, controller: controller)
        }

        let manager = controller.workspaceManager
        guard let departingToken = manager.nativeManagedFocusToken ?? manager.activeNativeFullscreenFocusOwnerToken,
              departingToken.pid == pid,
              let departingEntry = manager.entry(for: departingToken),
              departingEntry.mode == .floating || allowsTiledAppTerminationRecovery(
                  for: departingEntry, controller: controller
              ),
              let preferredToken = appTerminationFocusTarget(for: departingEntry, manager: manager)
        else {
            return nil
        }

        let payload = AppTerminationFocusRecoveryPayload(
            departingToken: departingToken,
            departingMode: departingEntry.mode,
            workspaceId: departingEntry.workspaceId,
            preferredToken: preferredToken,
            phase: .recovering(
                fallbackPID: appTerminationFallbackPID(
                    fallbackPID,
                    departingToken: departingToken,
                    preferredToken: preferredToken
                )
            ),
            terminationHandled: true
        )
        let intent = controller.intentLedger.registerAppTerminationFocusRecovery(payload)
        controller.deadlineWheel.schedule(
            intentId: intent.id,
            after: Self.appTerminationFocusRecoveryTimeout
        )
        return (payload.workspaceId, payload.preferredToken)
    }

    func handleAppTerminationFocusRecoveryDeadline(
        intentId: IntentID,
        payload: AppTerminationFocusRecoveryPayload
    ) {
        guard let controller,
              controller.intentLedger.openAppTerminationFocusRecovery()?.intent.id == intentId
        else {
            return
        }

        switch payload.phase {
        case .verifying:
            verifyAppTerminationRecovery(intentId: intentId, payload: payload, controller: controller)

        case let .recovering(fallbackPID):
            _ = controller.intentLedger.markExpired(id: intentId)
            guard let fallbackPID,
                  frontmostApplicationPIDProvider() == fallbackPID
            else {
                return
            }
            if let activeRequest = controller.intentLedger.activeManagedRequest,
               activeRequest.token != payload.preferredToken,
               activeRequest.token.pid != fallbackPID
            {
                return
            }
            handleAppActivation(
                pid: fallbackPID,
                source: .workspaceDidActivateApplication,
                origin: .external
            )

        case .retiring:
            _ = controller.intentLedger.markExpired(id: intentId)
        }
    }

    func completeAppTerminationFocusRecoveryIfNeeded(_ token: WindowToken) {
        guard let controller,
              let open = controller.intentLedger.openAppTerminationFocusRecovery(),
              open.payload.preferredToken == token
        else {
            return
        }
        let fallbackPID = open.payload.phase.fallbackPID
        controller.intentLedger.updateAppTerminationFocusRecovery(id: open.intent.id) {
            $0.phase = .retiring(fallbackPID: fallbackPID)
        }
        controller.deadlineWheel.schedule(intentId: open.intent.id, after: .zero)
    }

    func preservesAppTerminationRecoveryViewport(
        for token: WindowToken,
        frame preferredFrame: CGRect?,
        in monitorFrame: CGRect
    ) -> Bool {
        guard let payload = controller?.intentLedger.openAppTerminationFocusRecovery()?.payload,
              payload.preferredToken == token
        else { return false }
        // A departing tile takes its column with it, so a successor outside the viewport must scroll into view.
        return payload.departingMode == .floating || preferredFrame.map { monitorFrame.contains($0) } == true
    }

    private func appTerminationFocusTarget(
        for departing: WindowState,
        manager: WorkspaceManager
    ) -> WindowToken? {
        if departing.mode == .tiling, isSuspendedFullscreenTile(departing.token, manager: manager),
           let target = manager.focusSessionSnapshot.tiledFocusHistory.first(where: { token in
               token.pid != departing.pid
                   && manager.eligibleFocusCandidate(token, in: departing.workspaceId, mode: .tiling) != nil
                   && !manager.isNativeFullscreenSuspended(token)
           })
        {
            return target
        }
        return appTerminationFocusTarget(
            mode: departing.mode, workspaceId: departing.workspaceId, departingPID: departing.pid, manager: manager
        )
    }

    private func appTerminationFocusTarget(
        mode: TrackedWindowMode,
        workspaceId: WorkspaceDescriptor.ID,
        departingPID: pid_t,
        manager: WorkspaceManager
    ) -> WindowToken? {
        switch mode {
        case .floating:
            guard let target = manager.preferredFocusToken(in: workspaceId), target.pid != departingPID
            else { return nil }
            return target
        case .tiling:
            return manager.mostRecentFocusToken(in: workspaceId, excludingPID: departingPID)
        }
    }

    private func isSuspendedFullscreenTile(_ token: WindowToken, manager: WorkspaceManager) -> Bool {
        manager.nativeFullscreenRecord(for: token)?.transition == .suspended
    }

    private func allowsTiledAppTerminationRecovery(
        for departingEntry: WindowState,
        controller: WMController
    ) -> Bool {
        guard isWorkspaceActive(departingEntry.workspaceId) else { return false }
        return controller.intentLedger.activeManagedRequest.map { $0.token.pid == departingEntry.pid } ?? true
    }

    private func hasExplicitFocusIntent(forPID pid: pid_t) -> Bool {
        hasRecentMouseFocusIntent(forPID: pid)
            || controller?.intentLedger.activeManagedRequest?.token.pid == pid
    }

    private func appTerminationFallbackPID(
        _ pid: pid_t?,
        payload: AppTerminationFocusRecoveryPayload
    ) -> pid_t? {
        appTerminationFallbackPID(
            pid,
            departingToken: payload.departingToken,
            preferredToken: payload.preferredToken
        )
    }

    private func appTerminationFallbackPID(
        _ pid: pid_t?,
        departingToken: WindowToken,
        preferredToken: WindowToken
    ) -> pid_t? {
        guard let pid,
              pid != departingToken.pid,
              pid != preferredToken.pid
        else {
            return nil
        }
        return pid
    }

    private func cancelAppTerminationFocusRecovery(_ intentId: IntentID) {
        guard let controller else { return }
        _ = controller.intentLedger.cancel(id: intentId)
        controller.deadlineWheel.cancel(intentId: intentId)
    }
}

extension AppTerminationFocusRecoveryPhase {
    fileprivate var candidatePID: pid_t? {
        guard case let .verifying(candidatePID, _, _) = self else { return nil }
        return candidatePID
    }

    fileprivate var fallbackPID: pid_t? {
        switch self {
        case .verifying:
            nil
        case let .recovering(fallbackPID),
             let .retiring(fallbackPID):
            fallbackPID
        }
    }
}

extension AXEventHandler {
    private func handleExistingAppTerminationFocusActivation(
        pid: pid_t,
        open: (intent: Intent, payload: AppTerminationFocusRecoveryPayload),
        controller: WMController
    ) -> Bool {
        if pid == open.payload.preferredToken.pid {
            return false
        }
        if hasExplicitFocusIntent(forPID: pid) {
            cancelAppTerminationFocusRecovery(open.intent.id)
            return false
        }
        if pid == open.payload.departingToken.pid {
            return true
        }

        switch open.payload.phase {
        case let .verifying(candidatePID, _, _):
            guard pid == candidatePID else {
                cancelAppTerminationFocusRecovery(open.intent.id)
                return false
            }
            return true

        case let .recovering(fallbackPID):
            guard let fallbackPID else {
                controller.intentLedger.updateAppTerminationFocusRecovery(id: open.intent.id) {
                    $0.phase = .recovering(fallbackPID: pid)
                }
                return true
            }
            guard pid == fallbackPID else {
                cancelAppTerminationFocusRecovery(open.intent.id)
                return false
            }
            return true

        case let .retiring(fallbackPID):
            guard fallbackPID == nil || pid == fallbackPID else {
                cancelAppTerminationFocusRecovery(open.intent.id)
                return false
            }
            return true
        }
    }

    private func resumeAppTerminationFocusRecovery(
        _ pending: AppTerminationFocusRecoveryPayload,
        fallbackPID: pid_t?,
        controller: WMController
    ) -> (workspaceId: WorkspaceDescriptor.ID, preferredToken: WindowToken)? {
        guard !pending.terminationHandled else { return nil }
        let resolvedFallbackPID = appTerminationFallbackPID(
            fallbackPID,
            payload: pending
        ) ?? appTerminationFallbackPID(
            pending.phase.fallbackPID,
            payload: pending
        ) ?? appTerminationFallbackPID(
            pending.phase.candidatePID,
            payload: pending
        )
        var payload = pending
        payload.phase = .recovering(fallbackPID: resolvedFallbackPID)
        payload.terminationHandled = true
        let intent = controller.intentLedger.registerAppTerminationFocusRecovery(payload)
        controller.deadlineWheel.schedule(
            intentId: intent.id,
            after: Self.appTerminationFocusRecoveryTimeout
        )
        return (payload.workspaceId, payload.preferredToken)
    }

    private func verifyAppTerminationRecovery(
        intentId: IntentID,
        payload: AppTerminationFocusRecoveryPayload,
        controller: WMController
    ) {
        guard case let .verifying(candidatePID, source, callbackGeneration) = payload.phase else { return }
        if hasExplicitFocusIntent(forPID: candidatePID) {
            _ = controller.intentLedger.markExpired(id: intentId)
            handleAppActivation(
                pid: candidatePID,
                source: source,
                origin: .appTerminationProbe,
                callbackGeneration: callbackGeneration
            )
            return
        }
        if applicationIsTerminatedProvider(payload.departingToken.pid) {
            var recoveryPayload = payload
            recoveryPayload.phase = .recovering(fallbackPID: candidatePID)
            let recoveryIntent = controller.intentLedger.registerAppTerminationFocusRecovery(
                recoveryPayload
            )
            controller.deadlineWheel.schedule(
                intentId: recoveryIntent.id,
                after: Self.appTerminationFocusRecoveryTimeout
            )
            if !EventIntake.post(
                .application(.terminated(
                    pid: payload.departingToken.pid,
                    frontmostPID: candidatePID
                ))
            ) {
                cancelAppTerminationFocusRecovery(recoveryIntent.id)
            }
            return
        }

        _ = controller.intentLedger.markExpired(id: intentId)
        handleAppActivation(
            pid: candidatePID,
            source: source,
            origin: .appTerminationProbe,
            callbackGeneration: callbackGeneration
        )
    }
}
