// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension AXFrameApplicationLedger {
    func prepareFrameApplication(
        _ target: AXFrameApplicationTarget,
        isRetry: Bool,
        verify: Bool = true,
        terminalObserver: AXFrameApplicationTerminalObserver?,
        pendingRetry: AXFrameRetryRequest? = nil,
        traceOrigin: FrameEffectTraceOrigin = .none,
        parentTraceRequestId: UInt64 = 0
    ) -> AXFrameEnqueueDecision {
        let preparation = AXFramePreparation(
            target: target,
            options: .init(
                isRetry: isRetry,
                verify: verify,
                terminalObserver: terminalObserver,
                traceOrigin: traceOrigin,
                parentTraceRequestId: parentTraceRequestId
            ),
            cachedState: appliedFrameStates.prepareTarget(target),
            pendingWrite: pendingFrameWrites[target.windowId]
        )
        if !isRetry, let pendingRetry,
           pendingRetry.delay > .zero || retryBudgetByWindowId[target.windowId]?.afterNativeFullscreen == true,
           let decision = preparation.coalescedRetryDecision(pendingRetry, observers: observers)
        {
            return decision
        }
        let shouldForceApply = forceApplyWindowIds.remove(target.windowId) != nil
        if !shouldForceApply, let decision = cachedEnqueueDecision(preparation) {
            return decision
        }
        let deliveries = !isRetry && observers.needsReplacement(
            for: target.windowId, expectedWindow: target.expectedWindow,
            targetFrame: target.frame, components: preparation.components
        ) ? cancelObserver(for: target.windowId) : []
        let existingObserverRequestId = observers.requestId(for: target.windowId)
        let canCheck = verify && !isRetry && !shouldForceApply && recentFrameWriteFailures[target.windowId] == nil
        let request = preparation.request(id: makeNextFrameApplicationRequestId(), canVerifyFirst: canCheck)
        publishPendingFrameWrite(request, preparation: preparation, shouldForceApply: shouldForceApply)
        observers.register(for: request, replacing: existingObserverRequestId, terminalObserver: terminalObserver)
        if !isRetry {
            retryBudgetByWindowId[target.windowId] = .init(afterNativeFullscreen: target.restoresNativeFullscreen)
        }
        preparation.recordPrepared(requestId: request.requestId)
        return AXFrameEnqueueDecision(request: request, deliveries: deliveries, shouldCancelPendingRetry: !isRetry)
    }

    private func cachedEnqueueDecision(_ preparation: AXFramePreparation) -> AXFrameEnqueueDecision? {
        if preparation.matchesPendingWrite {
            return preparation.coalescedDecision(observers: observers)
        }
        guard preparation.pendingWrite == nil else { return nil }
        let failure = recentFrameWriteFailures[preparation.target.windowId]
        if let failure, preparation.matchesTerminalRefusal(failure) {
            let requestId = preparation.options.terminalObserver == nil ? 0 : makeNextFrameApplicationRequestId()
            return preparation.refusedDecision(failure, requestId: requestId)
        }
        guard failure == nil, preparation.matchesVerifiedFrame else { return nil }
        let requestId = preparation.options.terminalObserver == nil ? 0 : makeNextFrameApplicationRequestId()
        return preparation.noOpDecision(requestId: requestId)
    }

    private func publishPendingFrameWrite(
        _ request: AXFrameApplicationRequest,
        preparation: borrowing AXFramePreparation,
        shouldForceApply: Bool
    ) {
        if let cachedState = preparation.cachedState, cachedState.convergedTargetFrame != nil {
            appliedFrameStates[request.windowId] = AXAppliedFrameState(
                frame: cachedState.frame,
                verifiedComponents: cachedState.verifiedComponents,
                target: nil
            )
        }
        if request.components.contains(.size) {
            appliedFrameStates.noteAcceptedSize(nil, for: request.windowId)
        }
        pendingFrameWrites[request.windowId] = AXPendingFrameWrite(
            frame: request.frame,
            components: request.components,
            verify: request.verify,
            allowsPostConfirmationReversion: preparation.target.allowsPostConfirmationReversion,
            widthPresetGeneration: preparation.target.widthPresetGeneration,
            expectedWindow: request.expectedWindow,
            requestId: request.requestId,
            traceRequestId: request.traceRequestId
        )
        if !preparation.options.isRetry,
           recentFrameWriteFailures[request.windowId]?.retainsTerminalSizeRefusal(
               components: request.components,
               enforcedSizeTarget: shouldForceApply ? nil : request.frame
           ) != true
        {
            recentFrameWriteFailures.removeValue(forKey: request.windowId)
        }
    }

    func handleFrameApplyResults(
        _ results: [AXFrameApplyResult],
        onAcceptedSuccess: (AXFrameApplyResult) -> Void = { _ in },
        onDiscardedResult: (AXFrameApplyResult) -> Void = { _ in }
    ) -> AXFrameApplyOutcome {
        var outcome = AXFrameApplyOutcome()
        for result in results {
            let resolvedWindowId = rekeyedWindowIds.resolve(for: result.windowId)
            let resultResolvedThroughRekey = resolvedWindowId != result.windowId
            var resolvedResult = resultResolvedThroughRekey ? result.rekeyed(to: resolvedWindowId) : result
            guard let pending = pendingFrameWrites[resolvedWindowId], pending.matchesResult(resolvedResult) else {
                if pendingFrameWrites[resolvedWindowId]?.noteSupersededResult(resolvedResult) == true {
                    appliedFrameStates.noteAcceptedSize(resolvedResult.targetFrame.size, for: resolvedWindowId)
                }
                onDiscardedResult(result)
                continue
            }

            let allowsReversion =
                pendingFrameWrites.removeValue(forKey: resolvedWindowId)?.allowsPostConfirmationReversion == true
            resolvedResult.widthPresetGeneration = pending.widthPresetGeneration

            if let confirmedFrame = resolvedResult.confirmedFrame {
                settleConfirmedFrame(
                    resolvedResult,
                    confirmedFrame: confirmedFrame,
                    allowsReversion: allowsReversion && !resultResolvedThroughRekey,
                    outcome: &outcome,
                    onAcceptedSuccess: onAcceptedSuccess
                )
                continue
            }

            appliedFrameStates.clearReversion(for: resolvedWindowId)
            let priorFailure = recordFrameWriteFailure(resolvedResult)
            if prepareFrameRetry(
                after: resolvedResult,
                resultResolvedThroughRekey: resolvedWindowId != result.windowId,
                outcome: &outcome
            ) {
                continue
            }
            settleTerminalFrameResult(
                resolvedResult,
                priorFailure: priorFailure,
                outcome: &outcome,
                onAcceptedSuccess: onAcceptedSuccess
            )
        }
        return outcome
    }

    private func settleConfirmedFrame(
        _ result: AXFrameApplyResult,
        confirmedFrame: CGRect,
        allowsReversion: Bool,
        outcome: inout AXFrameApplyOutcome,
        onAcceptedSuccess: (AXFrameApplyResult) -> Void
    ) {
        let windowId = result.windowId
        appliedFrameStates.confirm(result, frame: confirmedFrame, allowsReversion: allowsReversion)
        let observedRefusedSize = recentFrameWriteFailures[windowId]?
            .observedFrameShowsRefusedSize(result) == true
        if observedRefusedSize || recentFrameWriteFailures[windowId]?.retainsTerminalSizeRefusal(
            components: result.writeResult.components
        ) != true {
            recentFrameWriteFailures.removeValue(forKey: windowId)
        }
        retryBudgetByWindowId.removeValue(forKey: windowId)
        onAcceptedSuccess(result)
        outcome.deliveries.append(contentsOf: observers.complete(with: result))
        clearSettledRekeyMappings(to: windowId)
    }

    private func recordFrameWriteFailure(_ result: AXFrameApplyResult) -> AXRecentFrameWriteFailure? {
        let windowId = result.windowId
        let priorFailure = recentFrameWriteFailures[windowId]
        if let failure = AXRecentFrameWriteFailure.recording(result, priorFailure: priorFailure) {
            recentFrameWriteFailures[windowId] = failure
        }
        return priorFailure
    }

    private func prepareFrameRetry(
        after result: AXFrameApplyResult,
        resultResolvedThroughRekey: Bool,
        outcome: inout AXFrameApplyOutcome
    ) -> Bool {
        let windowId = result.windowId
        guard result.shouldRetryFrameWrite(resultResolvedThroughRekey: resultResolvedThroughRekey),
              let delay = retryBudgetByWindowId[windowId]?.nextDelay(for: result.writeResult.failureReason)
        else { return false }
        forceApplyWindowIds.insert(windowId)

        outcome.retries.append(
            AXFrameRetryRequest(
                requestId: result.requestId,
                pid: result.pid,
                windowId: windowId,
                expectedWindow: result.expectedWindow,
                frame: result.targetFrame,
                currentFrameHint: result.currentFrameHint,
                components: result.writeResult.components,
                traceRequestId: result.traceRequestId,
                widthPresetGeneration: result.widthPresetGeneration,
                delay: delay
            )
        )
        return true
    }

    private func settleTerminalFrameResult(
        _ result: AXFrameApplyResult,
        priorFailure: AXRecentFrameWriteFailure?,
        outcome: inout AXFrameApplyOutcome,
        onAcceptedSuccess: (AXFrameApplyResult) -> Void
    ) {
        let windowId = result.windowId
        retryBudgetByWindowId.removeValue(forKey: windowId)
        let assessment = AXFrameFailureAssessment(result: result, priorFailure: priorFailure)
        if assessment.stableSizeClamp {
            outcome.stableSizeClamps.append(result)
        }
        if let observedFrame = assessment.convergedFrame {
            settleSizeConvergence(
                result,
                observedFrame: observedFrame,
                outcome: &outcome,
                onAcceptedSuccess: onAcceptedSuccess
            )
            return
        }
        if let refusal = assessment.terminalRefusal {
            recentFrameWriteFailures[windowId]?.isTerminalRefusal = true
            outcome.terminalRefusals.append(refusal)
        }
        let deliveries = observers.complete(with: result)
        outcome.deliveries.append(contentsOf: deliveries)
        outcome.terminalFailures.append(result)
        clearSettledRekeyMappings(to: windowId)
    }

    private func settleSizeConvergence(
        _ result: AXFrameApplyResult,
        observedFrame: CGRect,
        outcome: inout AXFrameApplyOutcome,
        onAcceptedSuccess: (AXFrameApplyResult) -> Void
    ) {
        let windowId = result.windowId
        appliedFrameStates[windowId] = AXAppliedFrameState(
            frame: observedFrame,
            verifiedComponents: .all,
            target: .converged(result.targetFrame)
        )
        let acceptedResult = AXFrameApplyResult.acceptedSizeConvergenceResult(
            result,
            observedFrame: observedFrame
        )
        recentFrameWriteFailures.removeValue(forKey: windowId)
        FrameApplyTrace.recordAcceptedSizeConvergence(acceptedResult)
        onAcceptedSuccess(acceptedResult)
        outcome.deliveries.append(
            contentsOf: observers.complete(with: acceptedResult)
        )
        clearSettledRekeyMappings(to: windowId)
    }
}
