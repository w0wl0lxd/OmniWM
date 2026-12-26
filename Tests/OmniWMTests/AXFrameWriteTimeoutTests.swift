// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
final class AXFrameWriteTimeoutTests: XCTestCase {
    private let pid: pid_t = 764_920
    private let frame = CGRect(x: 10, y: 20, width: 300, height: 200)

    func testEveryCallSetsTheTimeoutAndResetsIt() {
        let app = FakeApp(frame: frame)
        let result = AXWindowService.setFrame(window(1), frame: frame, messenger: app.messenger())

        XCTAssertNil(result.failureReason)
        XCTAssertEqual(app.events, [
            "timeout 1.0", "AXFrame", "timeout 0.0",
            "timeout 1.0", "AXSize", "timeout 0.0",
            "timeout 1.0", "AXPosition", "timeout 0.0",
            "timeout 1.0", "AXFrame", "timeout 0.0"
        ])
    }

    func testAHungCallEndsTheWriteAndStillResetsTheTimeout() {
        let app = FakeApp(frame: frame, hangingOn: "AXSize")
        let result = AXWindowService.setFrame(
            window(1), frame: frame, currentFrameHint: frame, messenger: app.messenger()
        )

        XCTAssertEqual(result.failureReason, .timedOut)
        XCTAssertEqual(result.sizeError, .cannotComplete)
        XCTAssertFalse(result.didWriteSize)
        XCTAssertEqual(result.failureKind, .cannotComplete)
        XCTAssertEqual(app.events, ["timeout 1.0", "AXSize", "timeout 0.0"])
    }

    func testAHungFrameReadSendsNoWrite() {
        let app = FakeApp(frame: frame, hangingOn: "AXFrame")
        let result = AXWindowService.setFrame(window(1), frame: frame, messenger: app.messenger())

        XCTAssertEqual(result.failureReason, .timedOut)
        XCTAssertFalse(result.didWriteSize)
        XCTAssertEqual(app.events, ["timeout 1.0", "AXFrame", "timeout 0.0"])
    }

    func testAFastCannotCompleteStaysStale() {
        let app = FakeApp(frame: frame, hangingOn: "AXSize", hangNanoseconds: 1_000_000)
        let result = AXWindowService.setFrame(
            window(1), frame: frame, currentFrameHint: frame, messenger: app.messenger()
        )

        XCTAssertEqual(result.failureReason, .staleElement)
    }

    func testATimedOutWriteIsNeitherRefreshedNorRepeated() {
        let app = FakeApp(frame: frame, hangingOn: "AXSize")
        let messenger = app.messenger()
        let generations = LockedWindowGenerationMap()
        let result = applyFrameWriteRequest(
            request(1, generations: generations),
            pid: pid,
            generations: generations,
            writeFrame: {
                AXWindowService.setFrame(
                    $0, frame: $1, currentFrameHint: $2, components: $3, verify: $4, messenger: messenger
                )
            },
            refreshWindow: { _, _ in
                XCTFail("A hung app must not be queried again")
                return nil
            }
        )

        XCTAssertEqual(result.writeResult.failureReason, .timedOut)
        XCTAssertEqual(app.events.filter { $0 == "AXSize" }.count, 1)
    }

    func testADrainStopsCallingTheAppAfterItsFirstTimeout() {
        let app = FakeApp(frame: frame, hangingOn: "AXSize")
        let results = drain(app)

        XCTAssertEqual(results.map(\.writeResult.failureReason), [.timedOut, .timedOut, .timedOut])
        XCTAssertEqual(results.map(\.didAttemptWrite), [true, false, false])
        XCTAssertEqual(app.events.filter { $0 == "AXSize" }.count, 1)
    }

    func testAHungEnhancedUIProbeSkipsTheDrain() {
        let app = FakeApp(frame: frame, hangingOn: "AXEnhancedUserInterface")
        let results = drain(app)

        XCTAssertEqual(results.map(\.writeResult.failureReason), [.timedOut, .timedOut, .timedOut])
        XCTAssertEqual(results.map(\.didAttemptWrite), [false, false, false])
        XCTAssertEqual(app.events, ["timeout 1.0", "AXEnhancedUserInterface", "timeout 0.0"])
    }

    func testHungReadBeforeAWriteCancelsTheRestOfTheDrain() {
        let app = FakeApp(frame: frame, hangingOn: "AXFrame")
        let generations = LockedWindowGenerationMap()
        let requests = (1 ... 3).map { request($0, generations: generations, verifyBeforeWrite: $0 == 1) }
        let results = drain(app, items: items(requests), generations: generations)

        XCTAssertEqual(results.map(\.writeResult.failureReason), [.timedOut, .timedOut, .timedOut])
        XCTAssertEqual(results.map(\.didAttemptWrite), [true, false, false])
        XCTAssertEqual(app.events.filter { $0 == "AXFrame" }.count, 1)
        XCTAssertFalse(app.events.contains("AXSize"))
        XCTAssertFalse(app.events.contains("AXPosition"))
    }

    func testWindowsSkippedAfterATimeoutAreWrittenFirstInTheNextDrain() throws {
        for lane in [AppAXFrameLane.ordinary, .park] {
            let mailbox = AppAXFrameMailbox(lane: lane)
            let generations = LockedWindowGenerationMap()
            let requests = (1 ... 3).map { request($0, generations: generations) }
            var batch = try XCTUnwrap(mailbox.enqueue(requests) { _ in }.drain)
            var leaders: Set<Int> = []
            for _ in requests {
                let leader = try XCTUnwrap(batch.items.first).request.windowId
                XCTAssertTrue(leaders.insert(leader).inserted)
                let results = drain(
                    FakeApp(frame: frame, hangingOn: "AXSize"), items: batch.items, generations: generations, lane: lane
                )
                XCTAssertEqual(results.map(\.didAttemptWrite), [true, false, false])
                XCTAssertNil(mailbox.finish(drainId: batch.id, results: results).drain)
                batch = try XCTUnwrap(mailbox.enqueue(requests) { _ in }.drain)
                XCTAssertEqual(batch.items.last?.request.windowId, leader)
            }
            XCTAssertEqual(leaders, Set(requests.map(\.windowId)))
        }
    }

    func testATimedOutWriteIsRetriedWithBackoffBeforeItFails() throws {
        let ledger = AXFrameApplicationLedger()
        let target = AXFrameApplicationTarget(pid: pid, window: window(1), frame: frame)
        var request = try XCTUnwrap(
            ledger.prepareFrameApplication(target, isRetry: false, terminalObserver: nil).request
        )
        var delays: [Duration] = []
        for _ in AXFrameRetryBudget.timeoutDelays {
            let outcome = ledger.handleFrameApplyResults([failure(.timedOut, for: request)])
            XCTAssertTrue(outcome.terminalFailures.isEmpty)
            let retry = try XCTUnwrap(outcome.retries.first)
            XCTAssertEqual(retry.frame, frame)
            delays.append(retry.delay)
            request = try XCTUnwrap(ledger.prepareFrameApplication(
                retry.applicationTarget(windowId: request.windowId), isRetry: true, terminalObserver: nil
            ).request)
        }
        XCTAssertEqual(delays, [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)])

        let last = ledger.handleFrameApplyResults([failure(.timedOut, for: request)])
        XCTAssertTrue(last.retries.isEmpty)
        XCTAssertEqual(last.terminalFailures.count, 1)
    }

    func testOtherFailuresKeepTheirSingleImmediateRetry() throws {
        let ledger = AXFrameApplicationLedger()
        let target = AXFrameApplicationTarget(pid: pid, window: window(1), frame: frame)
        let first = try XCTUnwrap(
            ledger.prepareFrameApplication(target, isRetry: false, terminalObserver: nil).request
        )
        let retry = try XCTUnwrap(ledger.handleFrameApplyResults([failure(.staleElement, for: first)]).retries.first)
        XCTAssertEqual(retry.delay, .zero)

        let second = try XCTUnwrap(ledger.prepareFrameApplication(
            retry.applicationTarget(windowId: first.windowId), isRetry: true, terminalObserver: nil
        ).request)
        let outcome = ledger.handleFrameApplyResults([failure(.staleElement, for: second)])
        XCTAssertTrue(outcome.retries.isEmpty)
        XCTAssertEqual(outcome.terminalFailures.count, 1)
    }

    func testATimedOutParkStaysPendingAndBacksOff() throws {
        let ledger = AXParkFrameLedger()
        let target = AXFrameApplicationTarget(pid: pid, window: window(1), frame: frame, components: .position)
        var request = try XCTUnwrap(ledger.prepareParkFrameApplications([target], currentFrame: { _ in nil }).first)
        XCTAssertEqual(ledger.parkRetryDelay(for: request.windowId), .zero)

        for delay in AXFrameRetryBudget.timeoutDelays {
            request = try XCTUnwrap(ledger.processParkFrameApplyResults([failure(.timedOut, for: request)]).first)
            XCTAssertEqual(ledger.parkRetryDelay(for: request.windowId), delay)
            XCTAssertEqual(ledger.pendingParkFrameRequest(for: request.windowId), request)
        }

        XCTAssertTrue(ledger.processParkFrameApplyResults([failure(.timedOut, for: request)]).isEmpty)
        XCTAssertNil(ledger.pendingParkFrameRequest(for: request.windowId))
        XCTAssertTrue(ledger.pendingParkWindowIds.contains(request.windowId))
    }

    private func window(_ index: Int) -> AXWindowRef {
        AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: 764_920 + index)
    }

    private func request(
        _ index: Int, generations: LockedWindowGenerationMap, verifyBeforeWrite: Bool = false
    ) -> AppAXFrameWriteRequest {
        let window = window(index)
        return AppAXFrameWriteRequest(
            requestId: UInt64(index),
            pid: pid,
            windowId: window.windowId,
            expectedWindow: window,
            frame: frame,
            currentFrameHint: frame,
            generation: generations.nextGeneration(for: window.windowId),
            verify: true,
            verifyBeforeWrite: verifyBeforeWrite
        )
    }

    private func items(_ requests: [AppAXFrameWriteRequest]) -> [AppAXFrameMailbox.Item] {
        requests.enumerated().map { index, request in
            AppAXFrameMailbox.Item(submissionId: 1, index: index, request: request, enqueuedAt: nil)
        }
    }

    private func drain(_ app: FakeApp) -> [AXFrameApplyResult] {
        let generations = LockedWindowGenerationMap()
        let requests = (1 ... 3).map { request($0, generations: generations) }
        return drain(app, items: items(requests), generations: generations)
    }

    private func drain(
        _ app: FakeApp,
        items: [AppAXFrameMailbox.Item],
        generations: LockedWindowGenerationMap,
        lane: AppAXFrameLane = .ordinary
    ) -> [AXFrameApplyResult] {
        let messenger = app.messenger()
        let session = AppAXEnhancedUISession(
            AXUIElementCreateApplication(pid), cache: LockedEnhancedUIStateMap(),
            operations: .init(messenger: messenger)
        )
        return AppAXFrameBatchWriter(
            generations: generations,
            suppression: nil,
            hardSuppression: nil,
            trace: .init(
                context: .init(pid: pid, callbackGeneration: 0),
                bundleId: nil,
                lane: lane,
                drainId: 1
            ),
            messenger: messenger
        ).execute(items.span, axApp: session, isCancelled: { false })
    }

    private func failure(
        _ reason: AXFrameWriteFailureReason,
        for request: AXFrameApplicationRequest
    ) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: request.requestId,
            pid: request.pid,
            windowId: request.windowId,
            expectedWindow: request.expectedWindow,
            targetFrame: request.frame,
            currentFrameHint: request.currentFrameHint,
            writeResult: AXFrameWriteResult(
                observedFrame: nil,
                writeOrder: .sizeThenPosition,
                sizeError: .cannotComplete,
                positionError: .success,
                failureReason: reason,
                components: request.components
            ),
            didAttemptWrite: true
        )
    }
}

private final class FakeApp: Sendable {
    private struct State {
        var events: [String] = []
        var uptimeNanoseconds: UInt64 = 0
    }

    private let state = Mutex(State())
    private let frame: CGRect
    private let hangingAttribute: String?
    private let hangNanoseconds: UInt64

    init(frame: CGRect, hangingOn attribute: String? = nil, hangNanoseconds: UInt64 = 1_000_000_000) {
        self.frame = frame
        hangingAttribute = attribute
        self.hangNanoseconds = hangNanoseconds
    }

    var events: [String] {
        state.withLock { $0.events }
    }

    func messenger() -> AXFrameMessenger {
        AXFrameMessenger(
            timeout: AXFrameMessenger.frameWriteTimeout,
            setTimeout: { _, timeout in self.state.withLock { $0.events.append("timeout \(timeout)") } },
            writeAttribute: { _, attribute, _ in self.answers(attribute as String) ? .success : .cannotComplete },
            copyAttribute: { _, attribute in
                (self.answers(attribute as String) ? .attributeUnsupported : .cannotComplete, nil)
            },
            readFrame: { _ in self.answers("AXFrame") ? self.frame : nil },
            uptimeNanoseconds: { self.state.withLock { $0.uptimeNanoseconds } }
        )
    }

    private func answers(_ attribute: String) -> Bool {
        state.withLock {
            $0.events.append(attribute)
            guard attribute == hangingAttribute else { return true }
            $0.uptimeNanoseconds += hangNanoseconds
            return false
        }
    }
}
