// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation

enum AXClosingFrameWriteOutcome: Equatable {
    case ineligible
    case attempted(AXFrameWriteResult, nanoseconds: UInt64)
}

func applyClosingFrameWriteRequest(
    _ request: AppAXClosingFrameWriteRequest,
    generations: LockedClosingFrameGenerationMap,
    isCancelled: () -> Bool = { false },
    writeFrame: (AXWindowRef, CGRect, CGRect?, Bool) -> AXFrameWriteResult = {
        AXWindowService.setFrame($0, frame: $1, currentFrameHint: $2, verify: $3, messenger: .bounded)
    }
) -> AXClosingFrameWriteOutcome {
    guard !isCancelled(),
          generations.isCurrent(request.generation, for: request.target.animationId)
    else {
        return .ineligible
    }
    let startedNs = DispatchTime.now().uptimeNanoseconds
    let result = writeFrame(
        request.target.expectedWindow,
        request.target.frame,
        request.target.currentFrameHint,
        false
    )
    return .attempted(result, nanoseconds: DispatchTime.now().uptimeNanoseconds &- startedNs)
}

func applyFrameWriteRequest(
    _ request: AppAXFrameWriteRequest,
    pid: pid_t,
    callbackGeneration: UInt64 = 0,
    generations: LockedWindowGenerationMap,
    writeFrame: (AXWindowRef, CGRect, CGRect?, AXFrameComponents, Bool) -> AXFrameWriteResult = {
        AXWindowService.setFrame(
            $0, frame: $1, currentFrameHint: $2, components: $3, verify: $4, messenger: .bounded
        )
    },
    readFrame: (AXWindowRef) -> (value: CGRect?, timedOut: Bool) = { AXFrameMessenger.bounded.frame(of: $0) },
    refreshWindow: (UInt32, pid_t) -> AXWindowRef? = {
        AXWindowService.axWindowRef(for: $0, pid: $1)
    },
    isCancelled: () -> Bool = { false },
    traceLane: AppAXFrameLane = .ordinary,
    traceAttempt: ((AppAXFrameWriteAttempt) -> Void)? = nil
) -> AXFrameApplyResult {
    let windowId = request.windowId

    let metricsToken = AXWriteMetrics.ContextToken(pid: pid, callbackGeneration: callbackGeneration)
    var didAttemptWrite = false
    let write = generations.isCurrent(request.generation, for: windowId) ? request : request.overtakenBySample()

    func performWrite(_ window: AXWindowRef, attempt: UInt8) -> AXFrameWriteResult {
        let result = executeFrameWriteAttempt(
            window,
            write: write,
            metricsToken: metricsToken,
            traceLane: traceLane,
            isInvalidated: { isCancelled() || !generations.isValid(request.generation, for: windowId) },
            writeFrame: writeFrame,
            traceAttempt: traceAttempt,
            attempt: attempt
        )
        didAttemptWrite = didAttemptWrite
            || (result.failureReason != .valueCreationFailed && result.failureReason != .cancelled)
        return result
    }

    let expectedWindow = request.expectedWindow
    if let result = write.resultBeforeWrite(generations: generations, readFrame: readFrame, trace: traceAttempt) {
        return result
    }
    let initialResult = performWrite(expectedWindow, attempt: 1)
    guard generations.isCurrent(request.generation, for: windowId) else {
        return cancelledFrameApplyResult(
            for: request,
            didAttemptWrite: didAttemptWrite,
            supersededWriteResult: initialResult
        )
    }
    if initialResult.shouldRetryAfterRefresh,
       generations.isCurrent(request.generation, for: windowId),
       let refreshedAXRef = refreshWindow(UInt32(windowId), pid)
    {
        return retryFrameWriteAfterRefresh(
            FrameWriteRefreshContext(
                request: request,
                pid: pid,
                expectedWindow: expectedWindow,
                refreshedAXRef: refreshedAXRef,
                initialResult: initialResult,
                generations: generations,
                didAttemptWrite: didAttemptWrite
            ),
            performWrite: performWrite
        )
    }

    return request.applyResult(pid: pid, writeResult: initialResult, didAttemptWrite: didAttemptWrite)
}

private struct FrameWriteRefreshContext {
    let request: AppAXFrameWriteRequest
    let pid: pid_t
    let expectedWindow: AXWindowRef
    let refreshedAXRef: AXWindowRef
    let initialResult: AXFrameWriteResult
    let generations: LockedWindowGenerationMap
    let didAttemptWrite: Bool
}

private func retryFrameWriteAfterRefresh(
    _ context: FrameWriteRefreshContext,
    performWrite: (AXWindowRef, UInt8) -> AXFrameWriteResult
) -> AXFrameApplyResult {
    let request = context.request
    let windowId = request.windowId
    guard AppAXContext.acceptsRefreshedFrameElement(
        cachedElement: context.expectedWindow.element,
        refreshedElement: context.refreshedAXRef.element,
        windowId: windowId,
        requestGeneration: request.generation,
        generations: context.generations
    ) else {
        return cancelledFrameApplyResult(for: request, didAttemptWrite: context.didAttemptWrite)
    }
    guard context.generations.isCurrent(request.generation, for: windowId) else {
        return cancelledFrameApplyResult(for: request, didAttemptWrite: context.didAttemptWrite)
    }
    if context.initialResult.sizeError == .invalidUIElement
        || context.initialResult.positionError == .invalidUIElement
    {
        return request.applyResult(
            pid: context.pid,
            writeResult: context.initialResult,
            didAttemptWrite: context.didAttemptWrite
        )
    }
    let retryResult = performWrite(context.refreshedAXRef, 2)
    guard context.generations.isCurrent(request.generation, for: windowId) else {
        return cancelledFrameApplyResult(
            for: request,
            didAttemptWrite: context.didAttemptWrite,
            supersededWriteResult: retryResult
        )
    }
    return request.applyResult(
        pid: context.pid,
        writeResult: retryResult,
        didAttemptWrite: context.didAttemptWrite
    )
}

private func cancelledFrameApplyResult(
    for request: AppAXFrameWriteRequest,
    didAttemptWrite: Bool = false,
    supersededWriteResult: AXFrameWriteResult? = nil
) -> AXFrameApplyResult {
    AXFrameApplyResult(
        requestId: request.requestId,
        pid: request.pid,
        windowId: request.windowId,
        expectedWindow: request.expectedWindow,
        targetFrame: request.frame,
        currentFrameHint: request.currentFrameHint,
        writeResult: .skipped(
            targetFrame: request.frame,
            currentFrameHint: request.currentFrameHint,
            failureReason: .cancelled,
            components: request.components
        ),
        didAttemptWrite: didAttemptWrite,
        supersededWriteResult: supersededWriteResult,
        traceRequestId: request.traceRequestId
    )
}

private struct AppAXFrameTraceContext {
    let request: AppAXFrameWriteRequest
    let metricsToken: AXWriteMetrics.ContextToken
    let lane: AppAXFrameLane

    func write(
        _ window: AXWindowRef,
        attempt: UInt8,
        isInvalidated: () -> Bool,
        traceAttempt: (AppAXFrameWriteAttempt) -> Void
    ) -> AXFrameWriteResult {
        let startedNs = DispatchTime.now().uptimeNanoseconds
        FrameEffectObservationTracker.shared.register(
            request,
            pid: metricsToken.pid,
            lane: lane,
            attempt: attempt,
            startedNs: startedNs
        )
        let options = AXWindowService.FrameWriteOptions(
            currentFrameHint: request.currentFrameHint,
            components: request.components,
            verify: request.verify,
            messenger: .bounded
        )
        let traced = AXWriteMetrics.shared.measure(metricsToken, lane: lane) {
            AXWindowService.setFrameTraced(window, frame: request.frame, options: options, isInvalidated: isInvalidated)
        } failure: { $0.result.failureKind }
        traceAttempt(.init(number: attempt, startedNs: startedNs, timing: traced.timing, result: traced.result))
        return traced.result
    }
}

private func executeFrameWriteAttempt(
    _ window: AXWindowRef,
    write: AppAXFrameWriteRequest,
    metricsToken: AXWriteMetrics.ContextToken,
    traceLane: AppAXFrameLane,
    isInvalidated: () -> Bool,
    writeFrame: (AXWindowRef, CGRect, CGRect?, AXFrameComponents, Bool) -> AXFrameWriteResult = {
        AXWindowService.setFrame(
            $0, frame: $1, currentFrameHint: $2, components: $3, verify: $4, messenger: .bounded
        )
    },
    traceAttempt: ((AppAXFrameWriteAttempt) -> Void)? = nil,
    attempt: UInt8 = 1
) -> AXFrameWriteResult {
    if let traceAttempt {
        return AppAXFrameTraceContext(
            request: write,
            metricsToken: metricsToken,
            lane: traceLane
        ).write(window, attempt: attempt, isInvalidated: isInvalidated, traceAttempt: traceAttempt)
    }
    return AXWriteMetrics.shared.measure(metricsToken, lane: traceLane) {
        writeFrame(window, write.frame, write.currentFrameHint, write.components, write.verify)
    } failure: { $0.failureKind }
}

extension AppAXFrameWriteRequest {
    fileprivate borrowing func resultBeforeWrite(
        generations: LockedWindowGenerationMap,
        readFrame: (AXWindowRef) -> (value: CGRect?, timedOut: Bool),
        trace: ((AppAXFrameWriteAttempt) -> Void)?
    ) -> AXFrameApplyResult? {
        guard generations.isValid(generation, for: windowId) else { return cancelledFrameApplyResult(for: self) }
        guard verifyBeforeWrite else { return nil }
        let start = trace == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        let read = readFrame(expectedWindow)
        guard generations.isCurrent(generation, for: windowId) else {
            return cancelledFrameApplyResult(
                for: self,
                didAttemptWrite: read.timedOut,
                supersededWriteResult: read.timedOut ? AXWindowService.timedOutBeforeWrite : nil
            )
        }
        let result: AXFrameApplyResult
        if read.timedOut {
            result = applyResult(
                pid: pid,
                writeResult: AXWindowService.timedOutBeforeWrite,
                didAttemptWrite: true
            )
        } else if let observed = read.value, axFrameMatches(observed, target: frame, components: components) {
            result = AXFrameApplyResult.successfulNoOpFrameApplyResult(
                requestId: requestId,
                target: .init(pid: pid, window: expectedWindow, frame: frame),
                observedFrame: observed,
                components: components,
                traceRequestId: traceRequestId
            )
        } else {
            return nil
        }
        if let trace {
            let timing = AXFrameSetterTiming(verificationNs: DispatchTime.now().uptimeNanoseconds &- start)
            trace(.init(number: 1, startedNs: start, timing: timing, result: result.writeResult))
        }
        return result
    }

    fileprivate func applyResult(
        pid: pid_t,
        writeResult: AXFrameWriteResult,
        didAttemptWrite: Bool
    ) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: requestId,
            pid: pid,
            windowId: windowId,
            expectedWindow: expectedWindow,
            targetFrame: frame,
            currentFrameHint: currentFrameHint,
            writeResult: writeResult,
            didAttemptWrite: didAttemptWrite,
            traceRequestId: traceRequestId
        )
    }
}
