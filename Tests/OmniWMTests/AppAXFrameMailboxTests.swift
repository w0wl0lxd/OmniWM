// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Darwin
import Dispatch
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
final class AppAXFrameMailboxTests: XCTestCase {
    func testDrainPreservesItemAttributionAndResults() {
        let generations = LockedWindowGenerationMap()
        let stale = request(id: 901, windowId: 991, generations: generations)
        let suppressed = request(id: 902, windowId: 992, generations: generations)
        generations.invalidateAndRemove(stale.windowId)
        let suppression = LockedWindowIdSet()
        suppression.insert(suppressed.windowId)
        let items = [stale, suppressed].enumerated().map { index, request in
            AppAXFrameMailbox.Item(submissionId: UInt64(index + 41), index: 0, request: request, enqueuedAt: nil)
        }
        let drain = AppAXFrameMailbox.Drain(id: 73, items: items)
        AppAXContextRuntimeMetrics.shared.beginCapture()
        AXWriteLatencyTrace.shared.beginCapture()
        defer {
            AppAXContextRuntimeMetrics.shared.endCapture()
            AXWriteLatencyTrace.shared.endCapture()
        }

        $appThreadToken.withValue(AppThreadToken(pid: stale.pid)) {
            let axApp = ThreadGuardedValue(AXUIElementCreateApplication(stale.pid))
            defer { axApp.destroy() }
            let execution = AppAXFrameDrainExecution(
                writer: AppAXFrameBatchWriter(
                    generations: generations,
                    suppression: suppression,
                    hardSuppression: nil,
                    trace: .init(
                        context: .init(pid: stale.pid, callbackGeneration: 17),
                        bundleId: nil,
                        lane: .ordinary,
                        drainId: drain.id
                    )
                ),
                axApp: axApp
            )
            for cancelled in [false, true] {
                let job = RunLoopJob()
                if cancelled { job.cancel() }
                let results = execution.execute(drain, job: job)
                XCTAssertEqual(results.map(\.requestId), [stale.requestId, suppressed.requestId])
                XCTAssertEqual(
                    results.map(\.writeResult.failureReason),
                    [.cancelled, cancelled ? .cancelled : .suppressed]
                )
                for (result, item) in zip(results, items) {
                    XCTAssertTrue(result.expectedWindow.element === item.request.expectedWindow.element)
                    XCTAssertEqual(result.targetFrame, item.request.frame)
                    XCTAssertEqual(result.currentFrameHint, item.request.currentFrameHint)
                    XCTAssertEqual(result.writeResult.components, item.request.components)
                }
            }
        }
        XCTAssertEqual(AppAXContextRuntimeMetrics.shared.snapshot().enhancedUICalls, 0)
        let trace = AXWriteLatencyTrace.shared.dump()
        XCTAssertTrue(trace.contains("submission=41 drain=73"))
        XCTAssertTrue(trace.contains("submission=42 drain=73"))
    }

    func testConcurrentAtomicCountersAreExactAndFreezeAfterEnd() {
        let metrics = AppAXContextRuntimeMetrics.shared
        metrics.beginCapture()

        DispatchQueue.concurrentPerform(iterations: 10_000) { _ in
            metrics.noteSubmitted(1, lane: .ordinary)
            metrics.noteEnhancedUICalls(1)
        }

        metrics.endCapture()
        let frozen = metrics.snapshot()
        metrics.noteSubmitted(1, lane: .ordinary)
        metrics.noteEnhancedUICalls(1)

        XCTAssertEqual(frozen.ordinarySubmitted, 10_000)
        XCTAssertEqual(frozen.enhancedUICalls, 10_000)
        XCTAssertEqual(metrics.snapshot(), frozen)
    }

    func testEndCapturePreservesAnAdmittedWritersCompleteSnapshot() {
        let metrics = AppAXContextRuntimeMetrics.shared
        let generations = LockedWindowGenerationMap()
        let frameRequest = request(id: 9_001, windowId: 9_002, generations: generations)
        let enqueuedAt = DispatchTime.now().uptimeNanoseconds
        let items = (0 ..< 100_000).map { index in
            AppAXFrameMailbox.Item(
                submissionId: 1,
                index: index,
                request: frameRequest,
                enqueuedAt: enqueuedAt
            )
        }
        let admitted = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        metrics.beginCapture()
        group.enter()
        DispatchQueue.global().async {
            metrics.withActiveCapture {
                admitted.signal()
                proceed.wait()
                metrics.recordStarted(items, lane: .ordinary)
            }
            group.leave()
        }
        guard admitted.wait(timeout: .now() + failureBound) == .success else {
            XCTFail("Concurrent writer was not admitted before the readiness deadline")
            proceed.signal()
            XCTAssertEqual(group.wait(timeout: .now() + failureBound), .success)
            metrics.endCapture()
            return
        }

        proceed.signal()
        metrics.endCapture()
        let frozen = metrics.snapshot()
        guard group.wait(timeout: .now() + failureBound) == .success else {
            XCTFail("Admitted writer did not finish before the cleanup deadline")
            return
        }

        XCTAssertEqual(frozen.ordinaryStarted, UInt64(items.count))
        XCTAssertEqual(frozen.queueWaitSamples, UInt64(items.count))
        XCTAssertEqual(metrics.snapshot(), frozen)
    }

    func testLatestPendingRequestReplacesOlderRequestWithExactlyOneCancellation() throws {
        let mailbox = AppAXFrameMailbox()
        let generations = LockedWindowGenerationMap()
        var completions: [[AXFrameApplyResult]] = []

        let first = request(id: 1, windowId: 41, generations: generations)
        let firstOutcome = mailbox.enqueue([first]) { completions.append($0) }
        let firstDrain = try XCTUnwrap(firstOutcome.drain)

        let second = request(id: 2, windowId: 41, generations: generations)
        XCTAssertNil(mailbox.enqueue([second]) { completions.append($0) }.drain)
        let third = request(id: 3, windowId: 41, generations: generations)
        let replacement = mailbox.enqueue([third]) { completions.append($0) }
        replacement.deliveries.forEach { $0.deliver() }

        XCTAssertNil(replacement.drain)
        XCTAssertEqual(completions.count, 1)
        XCTAssertEqual(completions[0].map(\.requestId), [2])
        XCTAssertEqual(completions[0][0].writeResult.failureReason, .cancelled)
        XCTAssertEqual(mailbox.pendingCount, 1)
        XCTAssertEqual(mailbox.inFlightCount, 1)

        let firstFinish = mailbox.finish(
            drainId: firstDrain.id,
            results: [skippedFrameApplyResult(for: first, reason: .suppressed)]
        )
        firstFinish.deliveries.forEach { $0.deliver() }
        let nextDrain = try XCTUnwrap(firstFinish.drain)
        let finalFinish = mailbox.finish(
            drainId: nextDrain.id,
            results: [skippedFrameApplyResult(for: third, reason: .suppressed)]
        )
        finalFinish.deliveries.forEach { $0.deliver() }

        XCTAssertEqual(completions.map { $0.first?.requestId }, [2, 1, 3])
    }

    func testWindowsSkippedByASupersededDrainAreWrittenFirstInTheNextDrain() throws {
        let mailbox = AppAXFrameMailbox()
        let generations = LockedWindowGenerationMap()
        let windowIds = [42, 43, 44]
        var nextRequestId: UInt64 = 0
        func newerFrames() -> [AppAXFrameWriteRequest] {
            windowIds.map {
                nextRequestId += 1
                return request(id: nextRequestId, windowId: $0, generations: generations)
            }
        }

        var drain = try XCTUnwrap(mailbox.enqueue(newerFrames()) { _ in }.drain)
        var attemptedWindowIds: [Int] = []
        for _ in 0 ..< 6 {
            XCTAssertNil(mailbox.enqueue(newerFrames()) { _ in }.drain)
            attemptedWindowIds.append(try XCTUnwrap(drain.items.first).request.windowId)
            drain = try XCTUnwrap(mailbox.finish(
                drainId: drain.id,
                results: drain.items.enumerated().map { index, item in
                    index == 0
                        ? attemptedResult(for: item.request)
                        : skippedFrameApplyResult(for: item.request, reason: .cancelled)
                }
            ).drain)
        }

        XCTAssertEqual(attemptedWindowIds, [42, 43, 44, 42, 43, 44])
    }

    func testAScrollingStripIsWrittenFromItsLeadingColumn() throws {
        let submitted = [103, 100, 105, 101, 104, 102]
        for step: CGFloat in [-40, 40] {
            let expected = step < 0 ? Array(100 ... 105) : Array((100 ... 105).reversed())
            let mailbox = AppAXFrameMailbox()
            let generations = LockedWindowGenerationMap()
            func tick(_ number: Int) -> [AppAXFrameWriteRequest] {
                submitted.map { windowId in
                    let settled = CGRect(x: CGFloat(windowId - 100) * 700, y: 20, width: 690, height: 900)
                    return request(
                        id: UInt64(number * 10 + windowId), windowId: windowId, generations: generations,
                        frame: settled.offsetBy(dx: step * CGFloat(number), dy: 0), currentFrameHint: settled
                    )
                }
            }

            let first = try XCTUnwrap(mailbox.enqueue(tick(3)) { _ in }.drain)
            XCTAssertEqual(first.items.map(\.request.windowId), expected)
            _ = mailbox.enqueue(tick(2)) { _ in }
            let reversed = try XCTUnwrap(mailbox.finish(
                drainId: first.id, results: first.items.map { attemptedResult(for: $0.request) }
            ).drain)
            XCTAssertEqual(reversed.items.map(\.request.windowId), Array(expected.reversed()))
        }
    }

    func testASkippedColumnIsWrittenBeforeTheLeadingColumn() throws {
        let mailbox = AppAXFrameMailbox()
        let generations = LockedWindowGenerationMap()
        func tick(_ number: Int) -> [AppAXFrameWriteRequest] {
            (100 ... 102).map { windowId in
                let settled = CGRect(x: CGFloat(windowId - 100) * 700, y: 20, width: 690, height: 900)
                return request(
                    id: UInt64(number * 10 + windowId), windowId: windowId, generations: generations,
                    frame: settled.offsetBy(dx: CGFloat(number) * -40, dy: 0), currentFrameHint: settled
                )
            }
        }
        let first = try XCTUnwrap(mailbox.enqueue(tick(1)) { _ in }.drain)
        _ = mailbox.enqueue(tick(2)) { _ in }
        let next = try XCTUnwrap(mailbox.finish(
            drainId: first.id,
            results: first.items.map {
                $0.request.windowId == 102
                    ? skippedFrameApplyResult(for: $0.request, reason: .timedOut)
                    : attemptedResult(for: $0.request)
            }
        ).drain)

        XCTAssertEqual(next.items.map(\.request.windowId), [102, 100, 101])
    }

    func testServedOrderFollowsAReboundWindowId() throws {
        let mailbox = AppAXFrameMailbox()
        let generations = LockedWindowGenerationMap()
        let served = request(id: 1, windowId: 42, generations: generations)
        let drain = try XCTUnwrap(mailbox.enqueue([served]) { _ in }.drain)
        _ = mailbox.enqueue([
            request(id: 2, windowId: 45, generations: generations),
            request(id: 3, windowId: 43, generations: generations)
        ]) { _ in }
        let afterServing = try XCTUnwrap(mailbox.finish(
            drainId: drain.id,
            results: [attemptedResult(for: served)]
        ).drain)
        XCTAssertEqual(afterServing.items.map(\.request.windowId), [45, 43])

        mailbox.drainOrder.move(from: 42, to: 46)
        _ = mailbox.enqueue([
            request(id: 4, windowId: 46, generations: generations),
            request(id: 5, windowId: 47, generations: generations)
        ]) { _ in }
        let afterRebind = try XCTUnwrap(mailbox.finish(
            drainId: afterServing.id,
            results: afterServing.items.map { attemptedResult(for: $0.request) }
        ).drain)
        XCTAssertEqual(afterRebind.items.map(\.request.windowId), [47, 46])
    }

    func testAWindowReboundDuringItsDrainIsCreditedUnderItsNewId() throws {
        let order = try drainOrder(ofNextWindowIds: [46, 47]) { $0.move(from: 42, to: 46) }
        XCTAssertEqual(order, [47, 46])
    }

    func testAWindowRemovedDuringItsDrainLeavesNoServedRecord() throws {
        XCTAssertEqual(try drainOrder(ofNextWindowIds: [42, 47]) { $0.remove(42) }, [42, 47])
        XCTAssertEqual(try drainOrder(ofNextWindowIds: [42, 47]) { $0.retainOnly([43]) }, [42, 47])
        XCTAssertEqual(try drainOrder(ofNextWindowIds: [42, 47]) { $0.retainOnly([42, 43]) }, [47, 42])
    }

    private func drainOrder(
        ofNextWindowIds nextWindowIds: [Int],
        changedWhileWindow42Drains change: (inout AppAXFrameDrainOrder) -> Void
    ) throws -> [Int] {
        let mailbox = AppAXFrameMailbox()
        let generations = LockedWindowGenerationMap()
        let served = request(id: 1, windowId: 42, generations: generations)
        let blocker = request(id: 2, windowId: 43, generations: generations)
        let drain = try XCTUnwrap(mailbox.enqueue([served]) { _ in }.drain)
        _ = mailbox.enqueue([blocker]) { _ in }
        change(&mailbox.drainOrder)
        let blockerDrain = try XCTUnwrap(mailbox.finish(
            drainId: drain.id,
            results: [attemptedResult(for: served)]
        ).drain)
        _ = mailbox.enqueue(nextWindowIds.enumerated().map { index, windowId in
            request(id: UInt64(index + 3), windowId: windowId, generations: generations)
        }) { _ in }
        let next = try XCTUnwrap(mailbox.finish(
            drainId: blockerDrain.id,
            results: [attemptedResult(for: blocker)]
        ).drain)
        return next.items.map(\.request.windowId)
    }

    private func attemptedResult(for request: AppAXFrameWriteRequest) -> AXFrameApplyResult {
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
                failureReason: .cancelled
            ),
            didAttemptWrite: true
        )
    }

    func testCancelAllCompletesInFlightAndPendingSubmissionsOnlyOnce() throws {
        let mailbox = AppAXFrameMailbox()
        let generations = LockedWindowGenerationMap()
        var completions: [[AXFrameApplyResult]] = []
        let first = request(id: 1, windowId: 51, generations: generations)
        let firstDrain = try XCTUnwrap(mailbox.enqueue([first]) { completions.append($0) }.drain)
        let second = request(id: 2, windowId: 52, generations: generations)
        _ = mailbox.enqueue([second]) { completions.append($0) }

        mailbox.cancelAll().forEach { $0.deliver() }
        let lateFinish = mailbox.finish(
            drainId: firstDrain.id,
            results: [skippedFrameApplyResult(for: first, reason: .suppressed)]
        )

        XCTAssertNil(lateFinish.drain)
        XCTAssertTrue(lateFinish.deliveries.isEmpty)
        XCTAssertEqual(completions.count, 2)
        XCTAssertEqual(Set(completions.compactMap { $0.first?.requestId }), [1, 2])
        XCTAssertTrue(completions.allSatisfy { $0.first?.writeResult.failureReason == .cancelled })
    }

    func testShutdownCompletesBothLanesAndRejectsNewWork() throws {
        for lane in [AppAXFrameLane.ordinary, .park] {
            try assertShutdownCompletesInFlightAndPendingSubmissions(lane: lane)
        }
    }

    private func assertShutdownCompletesInFlightAndPendingSubmissions(
        lane: AppAXFrameLane
    ) throws {
        let mailbox = AppAXFrameMailbox(lane: lane)
        let generations = LockedWindowGenerationMap()
        var completions: [[AXFrameApplyResult]] = []
        AppAXContextRuntimeMetrics.shared.beginCapture()
        defer { AppAXContextRuntimeMetrics.shared.endCapture() }
        let first = request(id: 1, windowId: 53, generations: generations)
        let firstDrain = try XCTUnwrap(mailbox.enqueue([first]) { completions.append($0) }.drain)
        let second = request(id: 2, windowId: 54, generations: generations)
        _ = mailbox.enqueue([second]) { completions.append($0) }

        mailbox.beginShutdown().forEach { $0.deliver() }
        let lateFinish = mailbox.finish(
            drainId: firstDrain.id,
            results: [skippedFrameApplyResult(for: first, reason: .suppressed)]
        )
        let third = request(id: 3, windowId: 55, generations: generations)
        let stopped = mailbox.enqueue([third]) { completions.append($0) }
        stopped.deliveries.forEach { $0.deliver() }

        XCTAssertNil(lateFinish.drain)
        XCTAssertTrue(lateFinish.deliveries.isEmpty)
        XCTAssertNil(stopped.drain)
        XCTAssertEqual(Set(completions.compactMap { $0.first?.requestId }), [1, 2, 3])
        XCTAssertTrue(completions.allSatisfy { $0.first?.writeResult.failureReason == .cancelled })
        let snapshot = AppAXContextRuntimeMetrics.shared.snapshot()
        switch lane {
        case .ordinary:
            XCTAssertEqual(snapshot.ordinarySubmitted, 3)
            XCTAssertEqual(snapshot.ordinaryCompleted, 3)
            XCTAssertEqual(snapshot.ordinaryCancelled, 3)
            XCTAssertEqual(snapshot.ordinaryPending, 0)
            XCTAssertEqual(snapshot.ordinaryInFlight, 0)
        case .park:
            XCTAssertEqual(snapshot.parkSubmitted, 3)
            XCTAssertEqual(snapshot.parkCompleted, 3)
            XCTAssertEqual(snapshot.parkCancelled, 3)
            XCTAssertEqual(snapshot.parkPending, 0)
            XCTAssertEqual(snapshot.parkInFlight, 0)
        case .closing:
            XCTFail("Unexpected closing lane")
        }
    }

    func testStaleOnlyBatchDoesNotTouchEnhancedUI() {
        let generations = LockedWindowGenerationMap()
        let request = request(id: 1, windowId: 61, generations: generations)
        generations.invalidateAndRemove(request.windowId)
        AppAXContextRuntimeMetrics.shared.beginCapture()

        let results = AppAXFrameBatchWriter(
            generations: generations,
            suppression: nil,
            hardSuppression: nil,
            trace: .init(
                context: .init(pid: request.pid, callbackGeneration: 0),
                bundleId: nil,
                lane: .ordinary,
                drainId: 0
            )
        ).execute(
            [AppAXFrameMailbox.Item(submissionId: 0, index: 0, request: request, enqueuedAt: nil)].span,
            axApp: AXUIElementCreateApplication(request.pid),
            isCancelled: { false }
        )
        AppAXContextRuntimeMetrics.shared.endCapture()
        let snapshot = AppAXContextRuntimeMetrics.shared.snapshot()

        XCTAssertEqual(results.first?.writeResult.failureReason, .cancelled)
        XCTAssertEqual(snapshot.staleBeforeIPC, 1)
        XCTAssertEqual(snapshot.enhancedUICalls, 0)
    }

    func testCancellationAfterPreflightSkipsWriteAndPreservesTraceAttribution() {
        let generations = LockedWindowGenerationMap()
        let request = request(id: 17, windowId: 410_104, generations: generations)
        let cache = LockedEnhancedUIStateMap.shared
        cache.store(false, for: request.pid)
        AppAXContextRuntimeMetrics.shared.beginCapture()
        AXWriteLatencyTrace.shared.beginCapture()
        defer {
            cache.invalidate(request.pid)
            AppAXContextRuntimeMetrics.shared.endCapture()
            AXWriteLatencyTrace.shared.endCapture()
        }
        var cancellationChecks = 0
        let results = AppAXFrameBatchWriter(
            generations: generations,
            suppression: nil,
            hardSuppression: nil,
            trace: .init(
                context: .init(pid: request.pid, callbackGeneration: 41),
                bundleId: "test.ax-writer",
                lane: .park,
                drainId: 29
            )
        ).execute(
            [AppAXFrameMailbox.Item(submissionId: 0, index: 0, request: request, enqueuedAt: nil)].span,
            axApp: AXUIElementCreateApplication(request.pid)
        ) {
            cancellationChecks += 1
            return cancellationChecks == 2
        }
        XCTAssertEqual(cancellationChecks, 2)
        XCTAssertEqual(results.map(\.requestId), [request.requestId])
        XCTAssertEqual(results.first?.writeResult.failureReason, .cancelled)
        XCTAssertEqual(AppAXContextRuntimeMetrics.shared.snapshot().enhancedUICalls, 0)
        let trace = AXWriteLatencyTrace.shared.dump()
        XCTAssertTrue(trace.contains("bundle=test.ax-writer context=41 lane=park submission=0 drain=29"))
        XCTAssertTrue(trace.contains("event=attempt win=410104 attempt=0"))
        XCTAssertTrue(trace.contains("outcome=failure/cancelled"))
        XCTAssertTrue(trace.contains("event=batch count=1"))
    }

    func testEnhancedUICacheExpiresAndAFreshProbeReplacesTheEnabledState() {
        let initialNow = ContinuousClock.now
        let now = Mutex(initialNow)
        let cache = LockedEnhancedUIStateMap(clock: { now.withLock { $0 } })
        let pid = pid_t(410_203)
        cache.store(false, for: pid)
        XCTAssertEqual(cache.state(for: pid), false)
        now.withLock { $0 = initialNow.advanced(by: .milliseconds(999)) }
        XCTAssertEqual(cache.state(for: pid), false)
        now.withLock { $0 = initialNow.advanced(by: .seconds(1)) }
        XCTAssertNil(cache.state(for: pid))
        XCTAssertNil(cache.state(for: pid))
        cache.store(false, for: pid)
        now.withLock { $0 = initialNow.advanced(by: .milliseconds(1_999)) }
        XCTAssertEqual(cache.state(for: pid), false)
        now.withLock { $0 = initialNow.advanced(by: .seconds(2)) }
        XCTAssertNil(cache.state(for: pid))
        cache.store(true, for: pid)
        now.withLock { $0 = initialNow.advanced(by: .milliseconds(2_499)) }
        XCTAssertEqual(cache.state(for: pid), true)
        now.withLock { $0 = initialNow.advanced(by: .milliseconds(2_500)) }
        XCTAssertNil(cache.state(for: pid))
        cache.store(true, for: pid)
        cache.store(false, for: pid)
        XCTAssertEqual(cache.state(for: pid), false)
    }

    func testEnhancedUIStateIsProbedAgainAfterAnIdleGapFollowingARestore() {
        let initialNow = ContinuousClock.now
        let now = Mutex(initialNow)
        let states = LockedEnhancedUIStateMap(clock: { now.withLock { $0 } })
        let pid = pid_t(410_204)
        let axApp = AXUIElementCreateApplication(pid)
        let metrics = AppAXContextRuntimeMetrics.shared
        metrics.beginCapture()
        defer { metrics.endCapture() }
        states.store(true, for: pid)

        now.withLock { $0 = initialNow.advanced(by: .milliseconds(400)) }
        let cached = AppAXEnhancedUIWriteScope(axApp: axApp, pid: pid, tracing: false, states: states)
        XCTAssertTrue(cached.wasEnabled)
        _ = cached.restore()
        XCTAssertEqual(metrics.snapshot().enhancedUICalls, 2)

        now.withLock { $0 = initialNow.advanced(by: .milliseconds(899)) }
        XCTAssertEqual(states.state(for: pid), true)
        now.withLock { $0 = initialNow.advanced(by: .milliseconds(900)) }
        let probed = AppAXEnhancedUIWriteScope(axApp: axApp, pid: pid, tracing: false, states: states)
        XCTAssertFalse(probed.wasEnabled)
        _ = probed.restore()
        XCTAssertEqual(metrics.snapshot().enhancedUICalls, 3)
        XCTAssertNil(states.state(for: pid))
    }

    func testEnhancedUICacheInvalidationRestoresProbe() {
        let generations = LockedWindowGenerationMap()
        let request = request(id: 1, windowId: 410_103, generations: generations)
        let cache = LockedEnhancedUIStateMap.shared
        cache.invalidate(request.pid)
        defer { cache.invalidate(request.pid) }
        let metrics = AppAXContextRuntimeMetrics.shared
        metrics.beginCapture()
        defer { metrics.endCapture() }
        _ = executeFrameWriteRequest(request, generations: generations)
        _ = executeFrameWriteRequest(request, generations: generations)
        XCTAssertEqual(metrics.snapshot().enhancedUICalls, 2)
        XCTAssertNil(cache.state(for: request.pid))
        cache.store(false, for: request.pid)
        _ = executeFrameWriteRequest(request, generations: generations)
        XCTAssertEqual(metrics.snapshot().enhancedUICalls, 2)
        XCTAssertEqual(cache.state(for: request.pid), false)
        cache.invalidate(request.pid)
        _ = executeFrameWriteRequest(request, generations: generations)
        XCTAssertEqual(metrics.snapshot().enhancedUICalls, 3)
        XCTAssertNil(cache.state(for: request.pid))
    }

    func testTenThousandHeldSubmissionsInBothLanesRemainBoundedAndCompleteExactlyOnce() throws {
        for lane in [AppAXFrameLane.ordinary, .park] {
            try assertTenThousandHeldSubmissionsRemainBounded(lane: lane)
        }
    }

    private func assertTenThousandHeldSubmissionsRemainBounded(
        lane: AppAXFrameLane
    ) throws {
        let mailbox = AppAXFrameMailbox(lane: lane)
        let generations = LockedWindowGenerationMap()
        var completionCounts: [UInt64: Int] = [:]
        var completedResults: [AXFrameApplyResult] = []
        var firstDrain: AppAXFrameMailbox.Drain?
        AppAXContextRuntimeMetrics.shared.beginCapture()
        defer { AppAXContextRuntimeMetrics.shared.endCapture() }

        for id in UInt64(1) ... 10_000 {
            let frameRequest = request(id: id, windowId: 71, generations: generations)
            let outcome = mailbox.enqueue([frameRequest]) { results in
                completionCounts[id, default: 0] += 1
                completedResults.append(contentsOf: results)
            }
            outcome.deliveries.forEach { $0.deliver() }
            if firstDrain == nil {
                firstDrain = outcome.drain
            } else {
                XCTAssertNil(outcome.drain)
            }
        }

        let held = AppAXContextRuntimeMetrics.shared.snapshot()
        XCTAssertEqual(mailbox.inFlightCount, 1)
        XCTAssertEqual(mailbox.pendingCount, 1)
        switch lane {
        case .ordinary:
            XCTAssertEqual(held.ordinarySubmitted, 10_000)
            XCTAssertEqual(held.ordinaryReplaced, 9_998)
            XCTAssertEqual(held.ordinaryCompleted, 9_998)
            XCTAssertEqual(held.ordinaryCancelled, 9_998)
            XCTAssertEqual(held.ordinaryPendingHighWater, 1)
            XCTAssertEqual(held.ordinaryInFlightHighWater, 1)
        case .park:
            XCTAssertEqual(held.parkSubmitted, 10_000)
            XCTAssertEqual(held.parkReplaced, 9_998)
            XCTAssertEqual(held.parkCompleted, 9_998)
            XCTAssertEqual(held.parkCancelled, 9_998)
            XCTAssertEqual(held.parkPendingHighWater, 1)
            XCTAssertEqual(held.parkInFlightHighWater, 1)
        case .closing:
            XCTFail("Unexpected closing lane")
        }

        let initialDrain = try XCTUnwrap(firstDrain)
        noteStarted(initialDrain.items, lane: lane)
        let next = mailbox.finish(
            drainId: initialDrain.id,
            results: initialDrain.items.map {
                skippedFrameApplyResult(for: $0.request, reason: .suppressed)
            }
        )
        next.deliveries.forEach { $0.deliver() }
        let finalDrain = try XCTUnwrap(next.drain)
        noteStarted(finalDrain.items, lane: lane)
        let final = mailbox.finish(
            drainId: finalDrain.id,
            results: finalDrain.items.map {
                skippedFrameApplyResult(for: $0.request, reason: .suppressed)
            }
        )
        final.deliveries.forEach { $0.deliver() }

        let completed = AppAXContextRuntimeMetrics.shared.snapshot()
        XCTAssertNil(final.drain)
        XCTAssertEqual(mailbox.inFlightCount, 0)
        XCTAssertEqual(mailbox.pendingCount, 0)
        XCTAssertEqual(completionCounts.count, 10_000)
        XCTAssertTrue(completionCounts.values.allSatisfy { $0 == 1 })
        XCTAssertEqual(completedResults.count, 10_000)
        XCTAssertEqual(
            completedResults.count(where: { $0.writeResult.failureReason == .cancelled }),
            9_998
        )
        switch lane {
        case .ordinary:
            XCTAssertEqual(completed.ordinaryCompleted, 10_000)
            XCTAssertEqual(completed.ordinaryCancelled, 9_998)
            XCTAssertEqual(completed.ordinaryStarted, 2)
        case .park:
            XCTAssertEqual(completed.parkCompleted, 10_000)
            XCTAssertEqual(completed.parkCancelled, 9_998)
            XCTAssertEqual(completed.parkStarted, 2)
        case .closing:
            XCTFail("Unexpected closing lane")
        }
        XCTAssertEqual(completed.queueWaitSamples, 2)
    }

    func testCaptureSeedsAndAggregatesAllFrameLanes() throws {
        let firstMailbox = AppAXFrameMailbox()
        let secondMailbox = AppAXFrameMailbox()
        let parkMailbox = AppAXFrameMailbox(lane: .park)
        let closingMailbox = AppAXClosingFrameMailbox()
        let firstGenerations = LockedWindowGenerationMap()
        let secondGenerations = LockedWindowGenerationMap()
        let parkGenerations = LockedWindowGenerationMap()

        let firstDrain = try XCTUnwrap(firstMailbox.enqueue([
            request(id: 1, windowId: 81, generations: firstGenerations)
        ]) { _ in }.drain)
        _ = firstMailbox.enqueue([
            request(id: 2, windowId: 82, generations: firstGenerations)
        ]) { _ in }
        let secondDrain = try XCTUnwrap(secondMailbox.enqueue([
            request(id: 3, windowId: 83, generations: secondGenerations),
            request(id: 4, windowId: 84, generations: secondGenerations)
        ]) { _ in }.drain)
        _ = secondMailbox.enqueue([
            request(id: 5, windowId: 85, generations: secondGenerations)
        ]) { _ in }
        let parkDrain = try XCTUnwrap(parkMailbox.enqueue([
            request(id: 6, windowId: 86, generations: parkGenerations)
        ]) { _ in }.drain)
        _ = parkMailbox.enqueue([
            request(id: 7, windowId: 87, generations: parkGenerations)
        ]) { _ in }
        let closingDrain = try XCTUnwrap(closingMailbox.enqueue([
            closingRequest(windowId: 91),
            closingRequest(windowId: 92)
        ]))
        _ = closingMailbox.enqueue([closingRequest(windowId: 93)])

        var initialDepths = firstMailbox.runtimeDepths
        initialDepths.add(secondMailbox.runtimeDepths)
        initialDepths.add(parkMailbox.runtimeDepths)
        initialDepths.add(closingMailbox.runtimeDepths)
        let initial = AppAXContextRuntimeMetrics.shared.beginCapture(initialDepths: initialDepths)
        defer { AppAXContextRuntimeMetrics.shared.endCapture() }

        XCTAssertEqual(initial.ordinaryPending, 2)
        XCTAssertEqual(initial.ordinaryInFlight, 3)
        XCTAssertEqual(initial.parkPending, 1)
        XCTAssertEqual(initial.parkInFlight, 1)
        XCTAssertEqual(initial.closingPending, 1)
        XCTAssertEqual(initial.closingInFlight, 2)
        XCTAssertEqual(initial.pending, 4)
        XCTAssertEqual(initial.inFlight, 6)
        XCTAssertEqual(initial.pendingHighWater, 4)
        XCTAssertEqual(initial.inFlightHighWater, 6)

        AppAXContextRuntimeMetrics.shared.noteOrdinaryStarted(firstDrain.items)
        AppAXContextRuntimeMetrics.shared.noteOrdinaryStarted(secondDrain.items)
        AppAXContextRuntimeMetrics.shared.noteParkStarted(parkDrain.items)
        AppAXContextRuntimeMetrics.shared.noteClosingStarted(closingDrain.requests.count)
        let started = AppAXContextRuntimeMetrics.shared.snapshot()
        XCTAssertEqual(started.ordinaryStarted, 3)
        XCTAssertEqual(started.parkStarted, 1)
        XCTAssertEqual(started.closingStarted, 2)
        XCTAssertEqual(started.queueWaitSamples, 0)

        _ = firstMailbox.enqueue([
            request(id: 8, windowId: 88, generations: firstGenerations)
        ]) { _ in }
        _ = parkMailbox.enqueue([
            request(id: 9, windowId: 89, generations: parkGenerations)
        ]) { _ in }
        _ = closingMailbox.enqueue([closingRequest(windowId: 94)])

        let expanded = AppAXContextRuntimeMetrics.shared.snapshot()
        XCTAssertEqual(expanded.ordinaryPending, 3)
        XCTAssertEqual(expanded.parkPending, 2)
        XCTAssertEqual(expanded.closingPending, 2)
        XCTAssertEqual(expanded.pending, 7)
        XCTAssertEqual(expanded.pendingHighWater, 7)
        XCTAssertEqual(expanded.inFlightHighWater, 6)
        XCTAssertEqual(expanded.ordinarySubmitted, 1)
        XCTAssertEqual(expanded.parkSubmitted, 1)
        XCTAssertEqual(expanded.closingSubmitted, 1)

        firstMailbox.cancelAll().forEach { $0.deliver() }
        secondMailbox.cancelAll().forEach { $0.deliver() }
        parkMailbox.cancelAll().forEach { $0.deliver() }
        closingMailbox.cancelAll()

        let drained = AppAXContextRuntimeMetrics.shared.snapshot()
        XCTAssertEqual(drained.pending, 0)
        XCTAssertEqual(drained.inFlight, 0)
        XCTAssertEqual(drained.pendingHighWater, 7)
        XCTAssertEqual(drained.inFlightHighWater, 6)
    }

    private func noteStarted(
        _ items: [AppAXFrameMailbox.Item],
        lane: AppAXFrameLane
    ) {
        switch lane {
        case .ordinary:
            AppAXContextRuntimeMetrics.shared.noteOrdinaryStarted(items)
        case .park:
            AppAXContextRuntimeMetrics.shared.noteParkStarted(items)
        case .closing:
            XCTFail("Unexpected closing lane")
        }
    }

    private func executeFrameWriteRequest(
        _ request: AppAXFrameWriteRequest,
        generations: LockedWindowGenerationMap
    ) -> [AXFrameApplyResult] {
        AppAXFrameBatchWriter(
            generations: generations,
            suppression: nil,
            hardSuppression: nil,
            trace: .init(
                context: .init(pid: request.pid, callbackGeneration: 0),
                bundleId: nil,
                lane: .ordinary,
                drainId: 0
            )
        ).execute(
            [AppAXFrameMailbox.Item(submissionId: 0, index: 0, request: request, enqueuedAt: nil)].span,
            axApp: AXUIElementCreateApplication(request.pid),
            isCancelled: { false }
        )
    }

    private func request(
        id: UInt64,
        windowId: Int,
        generations: LockedWindowGenerationMap,
        frame: CGRect = CGRect(x: 10, y: 20, width: 300, height: 200),
        currentFrameHint: CGRect? = nil
    ) -> AppAXFrameWriteRequest {
        let pid = pid_t(700_000 + windowId)
        return AppAXFrameWriteRequest(
            requestId: id,
            pid: pid,
            windowId: windowId,
            expectedWindow: AXWindowRef(
                element: AXUIElementCreateApplication(pid),
                windowId: windowId
            ),
            frame: frame,
            currentFrameHint: currentFrameHint,
            generation: generations.nextGeneration(for: windowId),
            verify: true
        )
    }

    private func closingRequest(windowId: Int) -> AppAXClosingFrameWriteRequest {
        let pid = pid_t(800_000 + windowId)
        return AppAXClosingFrameWriteRequest(
            target: AXClosingFrameTarget(
                animationId: UUID(),
                pid: pid,
                expectedWindow: AXWindowRef(
                    element: AXUIElementCreateApplication(pid),
                    windowId: windowId
                ),
                frame: CGRect(x: 20, y: 30, width: 200, height: 100),
                currentFrameHint: nil
            ),
            generation: 1
        )
    }
}
