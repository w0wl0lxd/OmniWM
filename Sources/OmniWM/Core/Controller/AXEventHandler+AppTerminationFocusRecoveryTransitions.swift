// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension AppTerminationFocusRecoveryPhase {
    var candidatePID: pid_t? {
        guard case let .verifying(candidatePID, _, _) = self else { return nil }
        return candidatePID
    }

    var fallbackPID: pid_t? {
        switch self {
        case .verifying:
            nil
        case let .recovering(fallbackPID),
             let .retiring(fallbackPID):
            fallbackPID
        }
    }
}

@MainActor
extension AXEventHandler {
    func handleExistingAppTerminationFocusActivation(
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

    func resumeAppTerminationFocusRecovery(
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

    func verifyAppTerminationRecovery(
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
