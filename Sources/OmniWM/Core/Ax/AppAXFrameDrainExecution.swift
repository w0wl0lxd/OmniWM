// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation

struct AppAXFrameDrainExecution: Sendable {
    let writer: AppAXFrameBatchWriter
    let axApp: ThreadGuardedValue<AppAXEnhancedUISession>

    var holdEnhancedUI = false

    func execute(_ drain: AppAXFrameMailbox.Drain, job: RunLoopJob) -> [AXFrameApplyResult] {
        guard let axApp = axApp.valueIfExists else {
            return drain.items.map {
                skippedFrameApplyResult(for: $0.request, reason: .cancelled)
            }
        }
        let results = writer.execute(
            drain.items.span,
            axApp: axApp,
            holdEnhancedUI: holdEnhancedUI,
            isCancelled: { job.isCancelled }
        )
        if job.isCancelled, let pid = drain.items.first?.request.pid {
            LockedEnhancedUIStateMap.shared.invalidate(pid)
        }
        return results
    }
}

struct AppAXClosingFrameExecution: Sendable {
    let generations: LockedClosingFrameGenerationMap
    let suppression: LockedWindowIdSet
    let metricsToken: AXWriteMetrics.ContextToken

    func execute(_ drain: AppAXClosingFrameMailbox.Drain, job: RunLoopJob) -> Int {
        AppAXContextRuntimeMetrics.shared.noteClosingStarted(drain.requests.count)
        var cancelledCount = 0
        var hasTimedOut = false
        for request in drain.requests {
            let outcome = applyClosingFrameWriteRequest(
                request,
                generations: generations,
                isCancelled: {
                    hasTimedOut || job.isCancelled || suppression.isHardSuppressed(for: request.target.windowId)
                }
            )
            generations.removeIfCurrent(
                request.generation,
                for: request.target.animationId
            )
            switch outcome {
            case .ineligible:
                cancelledCount += 1
            case let .attempted(result, nanoseconds):
                hasTimedOut = result.failureReason == .timedOut
                AXWriteMetrics.shared.record(
                    metricsToken,
                    lane: .closing,
                    nanoseconds: nanoseconds,
                    failure: result.failureKind
                )
            }
        }
        return cancelledCount
    }
}
