// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation

struct AppAXFrameBatchWriter {
    private let generations: LockedWindowGenerationMap
    private let suppression: LockedWindowIdSet?
    private let hardSuppression: LockedWindowIdSet?
    private let trace: AppAXFrameWriteTrace
    private let messenger: AXFrameMessenger

    init(
        generations: LockedWindowGenerationMap,
        suppression: LockedWindowIdSet?,
        hardSuppression: LockedWindowIdSet?,
        trace: AppAXFrameWriteTrace,
        messenger: AXFrameMessenger = .bounded
    ) {
        self.messenger = messenger
        self.generations = generations
        self.suppression = suppression
        self.hardSuppression = hardSuppression
        self.trace = trace
    }

    func execute(
        _ items: Span<AppAXFrameMailbox.Item>,
        axApp: borrowing AppAXEnhancedUISession,
        holdEnhancedUI: Bool = false,
        isCancelled: () -> Bool
    ) -> [AXFrameApplyResult] {
        let hasEligibleRequest = hasEligibleRequest(in: items, isCancelled: isCancelled)
        let latencyActive = trace.lane.supportsFrameEffectTracing && AXWriteLatencyTrace.shared.isActive
        guard hasEligibleRequest else {
            if !holdEnhancedUI { axApp.restoreNow() }
            return skippedResults(
                for: items,
                trace: latencyActive ? trace : nil,
                isCancelled: isCancelled
            )
        }
        let batchStartNs = latencyActive ? DispatchTime.now().uptimeNanoseconds : 0
        var enhancedUI = axApp.acquire(
            pid: trace.context.pid, tracing: latencyActive, confirming: holdEnhancedUI
        )
        var activeTrace = latencyActive ? trace : nil
        activeTrace?.enhancedUI = enhancedUI.wasEnabled
        let results = applyRequests(
            items,
            trace: activeTrace,
            appHasTimedOut: enhancedUI.hasTimedOut,
            isCancelled: isCancelled
        )
        if !holdEnhancedUI, enhancedUI.wasEnabled {
            let start = latencyActive ? DispatchTime.now().uptimeNanoseconds : 0
            axApp.restoreNow(confirming: false)
            if latencyActive {
                enhancedUI.timing.restoreNs = AppAXFrameWriteTrace.elapsedNanoseconds(
                    from: start, to: DispatchTime.now().uptimeNanoseconds
                )
            }
        }
        activeTrace?.recordBatch(count: items.count, startedNs: batchStartNs, timing: enhancedUI.timing)
        return results
    }

    private func hasEligibleRequest(
        in items: Span<AppAXFrameMailbox.Item>,
        isCancelled: () -> Bool
    ) -> Bool {
        var hasEligibleRequest = false
        var staleBeforeIPC = 0
        for index in items.indices {
            let request = items[index].request
            let reason = skipReason(for: request, isCancelled: isCancelled)
            hasEligibleRequest = hasEligibleRequest || reason == nil
            if reason == .cancelled,
               !generations.isValid(request.generation, for: request.windowId)
            {
                staleBeforeIPC += 1
            }
        }
        if AppAXContextRuntimeMetrics.shared.isActive {
            AppAXContextRuntimeMetrics.shared.noteStaleBeforeIPC(staleBeforeIPC)
        }
        return hasEligibleRequest
    }

    private func skippedResults(
        for items: Span<AppAXFrameMailbox.Item>,
        trace: AppAXFrameWriteTrace?,
        isCancelled: () -> Bool
    ) -> [AXFrameApplyResult] {
        var results: [AXFrameApplyResult] = []
        results.reserveCapacity(items.count)
        for index in items.indices {
            let item = items[index]
            let request = item.request
            let result = skippedFrameApplyResult(
                for: request,
                reason: skipReason(for: request, isCancelled: isCancelled) ?? .cancelled
            )
            if let trace {
                trace.recordSkipped(request, item: item, result: result)
            }
            results.append(result)
        }
        return results
    }

    private func applyRequests(
        _ items: Span<AppAXFrameMailbox.Item>,
        trace activeTrace: AppAXFrameWriteTrace?,
        appHasTimedOut: Bool,
        isCancelled: () -> Bool
    ) -> [AXFrameApplyResult] {
        var hasTimedOut = appHasTimedOut
        var results: [AXFrameApplyResult] = []
        results.reserveCapacity(items.count)
        for index in items.indices {
            let item = items[index]
            let request = item.request
            if let reason = skipReason(for: request, isCancelled: isCancelled) ?? (hasTimedOut ? .timedOut : nil) {
                let result = skippedFrameApplyResult(for: request, reason: reason)
                results.append(result)
                if let activeTrace {
                    activeTrace.recordSkipped(request, item: item, result: result)
                }
                continue
            }
            let result = applyRequest(request, item: item, trace: activeTrace, isCancelled: isCancelled)
            hasTimedOut = result.attemptedWriteResult?.failureReason == .timedOut
            results.append(result)
        }
        return results
    }

    private func applyRequest(
        _ request: AppAXFrameWriteRequest,
        item: AppAXFrameMailbox.Item,
        trace activeTrace: AppAXFrameWriteTrace?,
        isCancelled: () -> Bool
    ) -> AXFrameApplyResult {
        guard let activeTrace else {
            return applyFrameWriteRequest(
                request,
                pid: trace.context.pid,
                callbackGeneration: trace.context.callbackGeneration,
                generations: generations,
                writeFrame: { window, frame, currentFrameHint, components, verify in
                    AXWindowService.setFrame(
                        window,
                        frame: frame,
                        options: AXWindowService.FrameWriteOptions(
                            currentFrameHint: currentFrameHint,
                            components: components,
                            verify: verify,
                            messenger: messenger
                        ),
                        isInvalidated: {
                            isCancelled() || !generations.isValid(request.generation, for: request.windowId)
                        }
                    )
                },
                readFrame: { messenger.frame(of: $0) },
                isCancelled: isCancelled,
                traceLane: trace.lane
            )
        }
        return applyFrameWriteRequest(
            request,
            pid: trace.context.pid,
            callbackGeneration: trace.context.callbackGeneration,
            generations: generations,
            readFrame: { messenger.frame(of: $0) },
            isCancelled: isCancelled,
            traceLane: trace.lane,
            traceAttempt: { attempt in
                activeTrace.recordAttempt(request, item: item, attempt: attempt)
            }
        )
    }

    private func skipReason(
        for request: AppAXFrameWriteRequest,
        isCancelled: () -> Bool
    ) -> AXFrameWriteFailureReason? {
        if isCancelled() || !generations.isValid(request.generation, for: request.windowId) {
            return .cancelled
        }
        if hardSuppression?.isHardSuppressed(for: request.windowId) == true
            || suppression?.contains(request.windowId) == true
        {
            return .suppressed
        }
        return nil
    }
}
