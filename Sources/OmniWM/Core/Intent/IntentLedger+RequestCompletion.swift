// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension IntentLedger {
    // The deferred raise stands in for synchronous fronting. The first try and every retry
    // must reach a parked window and must not get lost when the app has no worker.
    func deferredRaiseReplacesFronting(for request: ManagedFocusRequest) -> Bool {
        defersRetryRaise(for: request) && deferredRetryRaise?.replacesFronting == true
    }

    @discardableResult
    func confirm(id: IntentID, source: ActivationEventSource? = nil) -> Intent? {
        retire(id: id, phase: .confirmed, source: source)
    }

    @discardableResult
    func cancel(id: IntentID) -> Intent? {
        retire(id: id, phase: .cancelled, source: nil)
    }

    @discardableResult
    func supersede(id: IntentID) -> Intent? {
        retire(id: id, phase: .superseded, source: nil)
    }

    @discardableResult
    func markExpired(id: IntentID) -> Intent? {
        retire(id: id, phase: .expired, source: nil)
    }

    @discardableResult
    func cancelManagedRequest(
        matching token: WindowToken? = nil,
        workspaceId: WorkspaceDescriptor.ID? = nil
    ) -> ManagedFocusRequest? {
        guard let request = activeManagedRequest else { return nil }

        let matchesToken = token.map { request.token == $0 } ?? true
        let matchesWorkspace = workspaceId.map { request.workspaceId == $0 } ?? true
        guard matchesToken, matchesWorkspace else { return nil }

        _ = cancel(id: request.requestId)
        deadlineWheel?.cancel(intentId: request.requestId)
        return request
    }

    @discardableResult
    func cancelManagedRequest(requestId: UInt64) -> ManagedFocusRequest? {
        guard let request = activeManagedRequest, request.requestId == requestId else {
            return nil
        }
        _ = cancel(id: requestId)
        deadlineWheel?.cancel(intentId: requestId)
        return request
    }

    @discardableResult
    func confirmAppRevealFocus(intentId: IntentID) -> AppRevealFocusPayload? {
        guard let open = openIntent(id: intentId),
              case let .appRevealFocus(payload) = open.kind,
              payload.pendingAppPIDs.isEmpty,
              let intent = confirm(id: intentId),
              case let .appRevealFocus(confirmedPayload) = intent.kind
        else {
            return nil
        }
        deadlineWheel?.cancel(intentId: intentId)
        return confirmedPayload
    }

    func cancelAppRevealFocus(intentId: IntentID) {
        guard cancel(id: intentId) != nil else { return }
        deadlineWheel?.cancel(intentId: intentId)
    }

    func cancelAppRevealFocus(pid: pid_t) {
        guard let open = openAppRevealFocusIntent(pid: pid) else { return }
        cancelAppRevealFocus(intentId: open.intent.id)
    }

    func rekey(from oldToken: WindowToken, to newToken: WindowToken) {
        var cancelledIntentIds: [IntentID] = []
        for index in entries.indices {
            switch entries[index].rekeyedKind(from: oldToken, to: newToken) {
            case .unchanged:
                continue
            case let .updated(kind):
                updateEntryKind(at: index, to: kind)
            case let .cancel(reason):
                let intentId = entries[index].id
                _ = retireWithoutTrim(id: intentId, phase: .cancelled, source: nil, reason: reason)
                cancelledIntentIds.append(intentId)
            }
        }
        rekeyDeferredRetryRaise(from: oldToken, to: newToken)
        if !cancelledIntentIds.isEmpty {
            trim()
            for intentId in cancelledIntentIds {
                deadlineWheel?.cancel(intentId: intentId)
            }
        }
    }

    func beginSameAppActivationHandoff(
        requestId: IntentID,
        sourceToken: WindowToken,
        isRetry: Bool = false
    ) -> ManagedFocusRequest? {
        guard let index = openIndex(where: { $0.id == requestId }),
              case let .focusWindow(token, workspaceId, requestPhase) = entries[index].kind,
              token.pid == sourceToken.pid,
              token != sourceToken,
              entries[index].origin.allowsSameAppHandoff
        else {
            return nil
        }
        let phase = ManagedFocusRequest.Phase.awaitingSameAppActivation(
            sourceToken: sourceToken,
            isRetry: isRetry
        )
        guard requestPhase != phase else { return entries[index].asManagedFocusRequest }
        updateEntryKind(
            at: index,
            to: .focusWindow(
                token: token,
                workspaceId: workspaceId,
                phase: phase
            )
        )
        deadlineWheel?.schedule(intentId: requestId, after: Self.sameAppActivationHandoffDeadline)
        return entries[index].asManagedFocusRequest
    }

    func completeSameAppActivationHandoff(requestId: IntentID) -> ManagedFocusRequest? {
        guard let index = openIndex(where: { $0.id == requestId }),
              case let .focusWindow(token, workspaceId, .awaitingSameAppActivation) = entries[index].kind
        else {
            return nil
        }
        updateEntryKind(
            at: index,
            to: .focusWindow(
                token: token,
                workspaceId: workspaceId,
                phase: .awaitingConfirmation
            )
        )
        deadlineWheel?.schedule(intentId: requestId, after: Self.activationSettleDeadline)
        return entries[index].asManagedFocusRequest
    }
}
