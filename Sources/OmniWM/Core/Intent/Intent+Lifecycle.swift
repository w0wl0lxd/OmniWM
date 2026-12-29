// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum IntentRekeyOutcome {
    case unchanged
    case updated(IntentKind)
    case cancel(AppVisibilityTrace.Reason?)
}

@MainActor
extension Intent {
    func rekeyedKind(from oldToken: WindowToken, to newToken: WindowToken) -> IntentRekeyOutcome {
        switch kind {
        case let .focusWindow(token, workspaceId, requestPhase):
            return rekeyedFocusKind(
                from: oldToken, to: newToken,
                token: token, workspaceId: workspaceId, requestPhase: requestPhase
            )
        case var .appTerminationFocusRecovery(payload)
            where payload.departingToken == oldToken || payload.preferredToken == oldToken:
            guard oldToken.pid == newToken.pid else {
                return phase == .pending ? .cancel(nil) : .unchanged
            }
            payload.rekey(from: oldToken, to: newToken)
            return .updated(.appTerminationFocusRecovery(payload))
        case let .appRevealFocus(payload):
            return rekeyedAppRevealFocusKind(from: oldToken, to: newToken, payload: payload)
        case var .replacementFocus(payload)
            where payload.anchorToken == oldToken || payload.protectedTokens.contains(oldToken):
            payload.rekey(from: oldToken, to: newToken)
            if payload.pid == oldToken.pid {
                payload.pid = newToken.pid
            }
            return .updated(.replacementFocus(payload))
        case var .sameAppCloseProbe(payload)
            where payload.focusedToken == oldToken || payload.observedToken == oldToken:
            guard oldToken.pid == newToken.pid else {
                return phase == .pending ? .cancel(nil) : .unchanged
            }
            payload.rekey(from: oldToken, to: newToken)
            return .updated(.sameAppCloseProbe(payload))
        default:
            return .unchanged
        }
    }

    private func rekeyedAppRevealFocusKind(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        payload: AppRevealFocusPayload
    ) -> IntentRekeyOutcome {
        var payload = payload
        let rekeysTarget = payload.token == oldToken
        if rekeysTarget {
            guard oldToken.pid == newToken.pid else {
                return phase == .pending ? .cancel(.pidChanged) : .unchanged
            }
            if phase == .pending {
                AppVisibilityTrace.record(
                    .reveal, pid: oldToken.pid, outcome: .rekeyed,
                    intentId: id, windowId: newToken.windowId,
                    workspaceId: payload.workspaceId,
                    intentGeneration: payload.coordinatedAppGenerations[oldToken.pid],
                    destination: payload.destination.traceDestination
                )
            }
            payload.token = newToken
        }
        let previousFingerprint = payload.focusFingerprint
        payload.focusFingerprint.rekey(from: oldToken, to: newToken)
        guard rekeysTarget || payload.focusFingerprint != previousFingerprint else {
            return .unchanged
        }
        return .updated(.appRevealFocus(payload))
    }

    private func rekeyedFocusKind(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        requestPhase: ManagedFocusRequest.Phase
    ) -> IntentRekeyOutcome {
        if oldToken.pid != newToken.pid,
           case let .awaitingSameAppActivation(sourceToken, _) = requestPhase,
           token == oldToken || sourceToken == oldToken
        {
            return phase == .pending ? .cancel(nil) : .unchanged
        }
        let rekeysTarget = token == oldToken
        let rekeyedTarget = rekeysTarget ? newToken : token
        var rekeyedPhase = requestPhase
        var rekeysSource = false
        if case let .awaitingSameAppActivation(sourceToken, isRetry) = requestPhase {
            let rekeyedSourceToken: WindowToken
            if sourceToken == oldToken {
                rekeyedSourceToken = newToken
                rekeysSource = true
            } else {
                rekeyedSourceToken = sourceToken
            }
            if rekeyedTarget == rekeyedSourceToken {
                rekeyedPhase = .awaitingConfirmation
            } else if rekeysSource {
                rekeyedPhase = .awaitingSameAppActivation(sourceToken: rekeyedSourceToken, isRetry: isRetry)
            }
        }
        guard rekeysTarget || rekeysSource else { return .unchanged }
        return .updated(.focusWindow(
            token: rekeyedTarget,
            workspaceId: workspaceId,
            phase: rekeyedPhase
        ))
    }

    func recordRetirement(reason: AppVisibilityTrace.Reason?) {
        guard case let .appRevealFocus(payload) = kind else { return }
        let outcome: AppVisibilityTrace.Outcome
        let resolvedReason: AppVisibilityTrace.Reason?
        switch phase {
        case .pending:
            return
        case .confirmed:
            outcome = .confirmed
            resolvedReason = reason
        case .superseded:
            outcome = .cancelled
            resolvedReason = .superseded
        case .expired:
            outcome = .expired
            resolvedReason = reason
        case .cancelled:
            outcome = .cancelled
            resolvedReason = reason
        }
        AppVisibilityTrace.record(
            .reveal,
            pid: payload.token.pid,
            outcome: outcome,
            intentId: id,
            windowId: payload.token.windowId,
            workspaceId: payload.workspaceId,
            intentGeneration: payload.coordinatedAppGenerations[payload.token.pid],
            destination: payload.destination.traceDestination,
            reason: resolvedReason
        )
    }
}
