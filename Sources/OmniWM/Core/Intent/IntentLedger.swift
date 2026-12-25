// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
final class IntentLedger {
    static let capacity = 256
    static let activationSettleDeadline: Duration = .milliseconds(100)
    static let sameAppActivationHandoffDeadline: Duration = .milliseconds(20)
    static let appRevealDeadline: Duration = .seconds(2)
    private var managedFocusRetryMetricsActive = false
    private var managedFocusRetryMetrics = ManagedFocusRetryRuntimeSnapshot()

    var seqProvider: () -> UInt64 = { 0 }
    var clock: () -> ContinuousClock.Instant = { ContinuousClock().now }
    weak var deadlineWheel: DeadlineWheel?

    private(set) var entries: [Intent] = []
    private(set) var lastConfirmedManagedFocus: (token: WindowToken, origin: ManagedFocusOrigin)?
    private var nextIntentId: IntentID = 1
    private var intentIssuanceGeneration: UInt64 = 0
    private(set) var deferredRetryRaise: WorkerRaise?

    struct WorkerRaise {
        var request: ManagedFocusRequest
        var job: RunLoopJob?
        var required: Bool
        let checksNiriLandingCoverage: Bool
        let replacesFronting: Bool
    }

    func enableDeferredRetryRaise(
        for request: ManagedFocusRequest, required: Bool = false, landing: Bool = false, replacesFronting: Bool = false
    ) {
        cancelDeferredRetryRaise()
        guard activeManagedRequest(requestId: request.requestId) == request else { return }
        deferredRetryRaise = WorkerRaise(
            request: request, required: required, checksNiriLandingCoverage: landing, replacesFronting: replacesFronting
        )
    }

    func defersRetryRaise(for request: ManagedFocusRequest, requiringLandingCoverage: Bool = false) -> Bool {
        guard !requiringLandingCoverage || deferredRetryRaise?.checksNiriLandingCoverage == true,
              let pending = deferredRetryRaise?.request else { return false }
        return pending.requestId == request.requestId
            && pending.token == request.token
            && pending.workspaceId == request.workspaceId
    }

    func beginDeferredRetryRaise(for request: ManagedFocusRequest) -> RunLoopJob? {
        guard defersRetryRaise(for: request), deferredRetryRaise?.job == nil,
              deferredRetryRaise?.required == true
              || activeManagedRequest(requestId: request.requestId)?.phase == .awaitingConfirmation
        else { return nil }
        let job = RunLoopJob()
        deferredRetryRaise?.job = job
        return job
    }

    func completeDeferredRetryRaise(job: RunLoopJob) -> ManagedFocusRequest? {
        guard let pending = deferredRetryRaise, pending.job === job else { return nil }
        guard let request = activeManagedRequest(requestId: pending.request.requestId),
              defersRetryRaise(for: request), request.phase == .awaitingConfirmation
        else {
            deferredRetryRaise = nil
            return nil
        }
        deferredRetryRaise?.job = nil
        deferredRetryRaise?.required = false
        return request
    }

    func cancelConfirmedWorkerRaise(unlessFocused token: WindowToken?) {
        guard let pending = deferredRetryRaise, pending.required,
              pending.request.token != token,
              activeManagedRequest(requestId: pending.request.requestId) == nil
        else { return }
        cancelDeferredRetryRaise()
    }

    private func cancelDeferredRetryRaise(rearmingRequest: Bool = false) {
        if rearmingRequest, let pending = deferredRetryRaise, pending.job != nil,
           activeManagedRequest(requestId: pending.request.requestId) != nil
        {
            deadlineWheel?.schedule(intentId: pending.request.requestId, after: Self.activationSettleDeadline)
        }
        deferredRetryRaise?.job?.cancel()
        deferredRetryRaise = nil
    }

    @discardableResult
    func registerActivateApp(pid: pid_t) -> Intent {
        if let index = openIndex(where: { $0.kind == .activateApp(pid: pid) }) {
            intentIssuanceGeneration &+= 1
            return entries[index]
        }
        return append(kind: .activateApp(pid: pid), origin: .keyboardOrProgrammatic)
    }

    @discardableResult
    func beginAppRevealFocus(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        handleIdentity: ObjectIdentifier,
        pendingApps: [pid_t: UInt64],
        focusFingerprint: AppRevealFocusFingerprint,
        destination: AppRevealFocusDestination = .window,
        origin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> Intent {
        for entry in entries where entry.phase == .pending {
            guard case .appRevealFocus = entry.kind else { continue }
            _ = supersede(id: entry.id)
            deadlineWheel?.cancel(intentId: entry.id)
        }

        let intent = append(
            kind: .appRevealFocus(
                AppRevealFocusPayload(
                    token: token,
                    workspaceId: workspaceId,
                    handleIdentity: handleIdentity,
                    coordinatedAppGenerations: pendingApps,
                    pendingAppPIDs: Set(pendingApps.keys),
                    focusIntentWatermark: newestFocusIntentId(),
                    focusFingerprint: focusFingerprint,
                    destination: destination
                )
            ),
            origin: origin
        )
        deadlineWheel?.schedule(intentId: intent.id, after: Self.appRevealDeadline)
        AppVisibilityTrace.record(
            .reveal,
            pid: token.pid,
            outcome: .issued,
            intentId: intent.id,
            windowId: token.windowId,
            workspaceId: workspaceId,
            intentGeneration: pendingApps[token.pid],
            destination: destination.traceDestination
        )
        return intent
    }

    func drainAppRevealFocus(
        intentId: IntentID,
        pid: pid_t,
        appVisibilityGeneration: UInt64
    ) -> AppRevealFocusDrainResult? {
        guard let index = openIndex(where: { $0.id == intentId }),
              case var .appRevealFocus(payload) = entries[index].kind,
              payload.pendingAppPIDs.contains(pid),
              let expectedGeneration = payload.coordinatedAppGenerations[pid]
        else {
            return nil
        }
        guard appVisibilityGeneration == expectedGeneration &+ 1 else {
            _ = retire(
                id: intentId,
                phase: .cancelled,
                source: nil,
                reason: .visibilityGenerationChanged
            )
            deadlineWheel?.cancel(intentId: intentId)
            return nil
        }
        payload.pendingAppPIDs.remove(pid)
        entries[index].kind = .appRevealFocus(payload)
        return payload.pendingAppPIDs.isEmpty ? .ready : .awaitingApps
    }

    @discardableResult
    func registerReplacementFocus(_ payload: ReplacementFocusPayload) -> Intent {
        append(kind: .replacementFocus(payload), origin: .keyboardOrProgrammatic)
    }

    func updateReplacementFocus(id: IntentID, _ mutate: (inout ReplacementFocusPayload) -> Void) {
        guard let index = openIndex(where: { $0.id == id }),
              case var .replacementFocus(payload) = entries[index].kind
        else {
            return
        }
        mutate(&payload)
        entries[index].kind = .replacementFocus(payload)
    }

    @discardableResult
    func registerSameAppCloseProbe(_ payload: SameAppCloseProbePayload) -> Intent {
        if let open = openSameAppCloseProbe() {
            _ = cancel(id: open.intent.id)
            deadlineWheel?.cancel(intentId: open.intent.id)
        }
        return append(kind: .sameAppCloseProbe(payload), origin: .keyboardOrProgrammatic)
    }

    @discardableResult
    func registerFocusPolicyLease(owner: FocusPolicyLeaseOwner) -> Intent {
        for entry in entries where entry.phase == .pending {
            guard case let .focusPolicyLease(existingOwner) = entry.kind,
                  existingOwner == owner
            else { continue }
            _ = retireWithoutTrim(id: entry.id, phase: .superseded, source: nil, reason: nil)
            deadlineWheel?.cancel(intentId: entry.id)
        }
        return append(kind: .focusPolicyLease(owner: owner), origin: .keyboardOrProgrammatic)
    }

    func updateSameAppCloseProbe(id: IntentID, _ mutate: (inout SameAppCloseProbePayload) -> Void) {
        guard let index = openIndex(where: { $0.id == id }),
              case var .sameAppCloseProbe(payload) = entries[index].kind
        else {
            return
        }
        mutate(&payload)
        entries[index].kind = .sameAppCloseProbe(payload)
    }

    @discardableResult
    func registerAppTerminationFocusRecovery(_ payload: AppTerminationFocusRecoveryPayload) -> Intent {
        if let open = openAppTerminationFocusRecovery() {
            _ = cancel(id: open.intent.id)
            deadlineWheel?.cancel(intentId: open.intent.id)
        }
        return append(kind: .appTerminationFocusRecovery(payload), origin: .keyboardOrProgrammatic)
    }

    func updateAppTerminationFocusRecovery(
        id: IntentID,
        _ mutate: (inout AppTerminationFocusRecoveryPayload) -> Void
    ) {
        guard let index = openIndex(where: { $0.id == id }),
              case var .appTerminationFocusRecovery(payload) = entries[index].kind
        else {
            return
        }
        mutate(&payload)
        entries[index].kind = .appTerminationFocusRecovery(payload)
    }

    func issuanceWatermark() -> UInt64 {
        intentIssuanceGeneration
    }

    func reset() {
        cancelDeferredRetryRaise()
        for entry in entries where entry.phase == .pending {
            deadlineWheel?.cancel(intentId: entry.id)
        }
        intentIssuanceGeneration &+= 1
        entries.removeAll(keepingCapacity: false)
        lastConfirmedManagedFocus = nil
    }

    func append(
        kind: IntentKind,
        origin: ManagedFocusOrigin
    ) -> Intent {
        let intent = Intent(
            id: nextIntentId,
            kind: kind,
            origin: origin,
            issuedAtSeq: seqProvider()
        )
        nextIntentId += 1
        intentIssuanceGeneration &+= 1
        entries.append(intent)
        trim()
        return intent
    }

    func retire(
        id: IntentID,
        phase: IntentPhase,
        source: ActivationEventSource?,
        reason: AppVisibilityTrace.Reason? = nil
    ) -> Intent? {
        guard let retired = retireWithoutTrim(id: id, phase: phase, source: source, reason: reason) else {
            return nil
        }
        trim()
        return retired
    }

    func retireWithoutTrim(
        id: IntentID,
        phase: IntentPhase,
        source: ActivationEventSource?,
        reason: AppVisibilityTrace.Reason?
    ) -> Intent? {
        guard let index = openIndex(where: { $0.id == id }) else { return nil }
        if deferredRetryRaise?.request.requestId == id,
           phase != .confirmed || deferredRetryRaise?.required != true
        {
            cancelDeferredRetryRaise()
        }
        entries[index].phase = phase
        entries[index].retiredAt = clock()
        if let source {
            entries[index].lastActivationSource = source
        }
        let retired = entries[index]
        retired.recordRetirement(reason: reason)
        return retired
    }

    func trim() {
        var overflow = entries.count - Self.capacity
        guard overflow > 0 else { return }
        entries.removeAll { entry in
            guard overflow > 0, entry.phase.isRetired else { return false }
            overflow -= 1
            return true
        }
    }

    func updateEntryKind(at index: Int, to kind: IntentKind) {
        entries[index].kind = kind
    }
}

extension IntentLedger {
    func rekeyDeferredRetryRaise(from oldToken: WindowToken, to newToken: WindowToken) {
        guard var pending = deferredRetryRaise, pending.request.token == oldToken else { return }
        guard pending.job == nil else {
            cancelDeferredRetryRaise(rearmingRequest: true)
            return
        }
        if let updatedRequest = activeManagedRequest(requestId: pending.request.requestId),
           updatedRequest.token == newToken
        {
            pending.request = updatedRequest
            deferredRetryRaise = pending
            return
        }
        guard activeManagedRequest(requestId: pending.request.requestId) == nil, pending.required else {
            cancelDeferredRetryRaise(rearmingRequest: true)
            return
        }
        pending.request = ManagedFocusRequest(
            requestId: pending.request.requestId,
            token: newToken,
            workspaceId: pending.request.workspaceId,
            origin: pending.request.origin,
            phase: pending.request.phase,
            retryCount: pending.request.retryCount,
            lastActivationSource: pending.request.lastActivationSource,
            status: pending.request.status
        )
        deferredRetryRaise = pending
    }

    func beginManagedRequest(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        origin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> ManagedFocusRequest {
        if let index = openIndex(where: {
            guard case let .focusWindow(currentToken, currentWorkspaceId, _) = $0.kind else { return false }
            return currentToken == token && currentWorkspaceId == workspaceId
        }) {
            intentIssuanceGeneration &+= 1
            entries[index].origin = entries[index].origin.merged(with: origin)
            if !entries[index].origin.allowsSameAppHandoff,
               case .focusWindow(token, workspaceId, .awaitingSameAppActivation) = entries[index].kind
            {
                entries[index].kind = .focusWindow(token: token, workspaceId: workspaceId, phase: .awaitingConfirmation)
            }
            if case .focusWindow(_, _, .awaitingConfirmation) = entries[index].kind {
                cancelDeferredRetryRaise()
                entries[index].retryCount = 0
                deadlineWheel?.schedule(intentId: entries[index].id, after: Self.activationSettleDeadline)
            } else {
                cancelDeferredRetryRaise(rearmingRequest: true)
            }
            return entries[index].asManagedFocusRequest!
        }

        cancelDeferredRetryRaise()
        for entry in entries where entry.phase == .pending && entry.kind.isFocusWindow {
            _ = supersede(id: entry.id)
            deadlineWheel?.cancel(intentId: entry.id)
        }

        let intent = append(
            kind: .focusWindow(token: token, workspaceId: workspaceId),
            origin: origin
        )
        deadlineWheel?.schedule(intentId: intent.id, after: Self.activationSettleDeadline)
        return intent.asManagedFocusRequest!
    }

    @discardableResult
    func retargetManagedRequest(
        requestId: IntentID,
        token: WindowToken,
        to workspaceId: WorkspaceDescriptor.ID
    ) -> ManagedFocusRequest? {
        guard let index = openIndex(where: { $0.id == requestId }),
              case let .focusWindow(currentToken, _, requestPhase) = entries[index].kind,
              currentToken == token
        else {
            return nil
        }
        if deferredRetryRaise?.request.requestId == requestId {
            cancelDeferredRetryRaise(rearmingRequest: true)
        }
        entries[index].kind = .focusWindow(
            token: token,
            workspaceId: workspaceId,
            phase: requestPhase
        )
        return entries[index].asManagedFocusRequest
    }

    func recordRetry(
        requestId: UInt64,
        source: ActivationEventSource,
        retryLimit: Int
    ) -> ManagedFocusRequest? {
        guard let index = openIndex(where: { $0.id == requestId }) else {
            return nil
        }
        guard case .focusWindow(_, _, .awaitingConfirmation) = entries[index].kind else {
            return nil
        }
        if managedFocusRetryMetricsActive {
            managedFocusRetryMetrics.attempts += 1
            if let lastSource = entries[index].lastActivationSource, lastSource != source {
                managedFocusRetryMetrics.sourceChanges += 1
            }
        }
        let nextAttempt = entries[index].retryCount + 1
        guard nextAttempt <= retryLimit else {
            if managedFocusRetryMetricsActive {
                managedFocusRetryMetrics.exhaustions += 1
            }
            return nil
        }

        entries[index].retryCount = nextAttempt
        entries[index].lastActivationSource = source
        deadlineWheel?.schedule(intentId: requestId, after: Self.activationSettleDeadline)
        if managedFocusRetryMetricsActive {
            managedFocusRetryMetrics.deadlineRearms += 1
        }
        return entries[index].asManagedFocusRequest
    }

    func beginManagedFocusRetryRuntimeCapture() {
        managedFocusRetryMetrics = ManagedFocusRetryRuntimeSnapshot()
        managedFocusRetryMetricsActive = true
    }

    func endManagedFocusRetryRuntimeCapture() {
        managedFocusRetryMetricsActive = false
    }

    func managedFocusRetryRuntimeSnapshot() -> ManagedFocusRetryRuntimeSnapshot {
        managedFocusRetryMetrics
    }

    @discardableResult
    func confirmManagedRequest(
        token: WindowToken,
        source: ActivationEventSource
    ) -> ManagedFocusRequest? {
        guard let request = activeManagedRequest, request.token == token else { return nil }
        if request.phase != .awaitingConfirmation,
           let index = lastIntentIndex(where: { $0.id == request.requestId }),
           case let .focusWindow(token, workspaceId, _) = entries[index].kind
        {
            entries[index].kind = .focusWindow(
                token: token,
                workspaceId: workspaceId,
                phase: .awaitingConfirmation
            )
        }
        guard let confirmed = confirm(id: request.requestId, source: source) else { return nil }
        deadlineWheel?.cancel(intentId: confirmed.id)
        lastConfirmedManagedFocus = (token: token, origin: confirmed.origin)
        return confirmed.asManagedFocusRequest
    }

    func rekeyManagedRequest(from oldToken: WindowToken, to newToken: WindowToken) {
        rekey(from: oldToken, to: newToken)
        if let lastConfirmedManagedFocus, lastConfirmedManagedFocus.token == oldToken {
            self.lastConfirmedManagedFocus = (token: newToken, origin: lastConfirmedManagedFocus.origin)
        }
    }

    func discardPendingFocus(_ token: WindowToken) {
        if deferredRetryRaise?.request.token == token {
            cancelDeferredRetryRaise()
        }
        if lastConfirmedManagedFocus?.token == token {
            lastConfirmedManagedFocus = nil
        }
    }
}
