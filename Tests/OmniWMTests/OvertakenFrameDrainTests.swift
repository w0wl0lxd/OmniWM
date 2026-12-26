// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
final class OvertakenFrameDrainTests: XCTestCase {
    private let pid: pid_t = 764_930
    private let frame = CGRect(x: 10, y: 20, width: 300, height: 200)

    func testADrainOvertakenByTheNextTickStillWritesEveryWindow() {
        let generations = LockedWindowGenerationMap()
        let requests = (1 ... 3).map { request($0, generation: generations.nextSampleGeneration(for: $0)) }
        for request in requests {
            _ = generations.nextSampleGeneration(for: request.windowId)
        }
        let app = RecordingApp()
        let results = execute(requests, generations: generations, app: app)

        XCTAssertEqual(results.map(\.didAttemptWrite), [true, true, true])
        XCTAssertEqual(results.map(\.writeResult.failureReason), [.cancelled, .cancelled, .cancelled])
        XCTAssertEqual(app.writes, ["AXPosition", "AXPosition", "AXPosition"])
        XCTAssertEqual(app.frameReads, 0)
    }

    func testAnOvertakenResizeStillWritesItsSizeOnceWithoutReadback() {
        let generations = LockedWindowGenerationMap()
        let resize = request(
            1, hint: frame.insetBy(dx: 20, dy: 0), generation: generations.nextSampleGeneration(for: 1)
        )
        _ = generations.nextSampleGeneration(for: 1)
        let app = RecordingApp()
        let results = execute([resize], generations: generations, app: app)

        XCTAssertEqual(Set(app.writes), ["AXPosition", "AXSize"])
        XCTAssertEqual(app.frameReads, 0)
        XCTAssertEqual(results.first?.attemptedWriteResult?.didWriteSize, true)
    }

    func testAWindowInvalidatedAfterATickIsSkippedWhileItsNeighboursAreWritten() {
        let invalidations: [(LockedWindowGenerationMap) -> Void] = [
            { _ = $0.nextGeneration(for: 2) },
            { $0.invalidateAndRemove(2) },
            { $0.invalidateAndMoveValue(from: 2, to: 9) },
            { $0.retainOnly([1, 3]) }
        ]
        for invalidate in invalidations {
            let generations = LockedWindowGenerationMap()
            let requests = (1 ... 3).map { request($0, generation: generations.nextSampleGeneration(for: $0)) }
            for request in requests {
                _ = generations.nextSampleGeneration(for: request.windowId)
            }
            invalidate(generations)
            let app = RecordingApp()
            let results = execute(requests, generations: generations, app: app)

            XCTAssertEqual(results.map(\.didAttemptWrite), [true, false, true])
            XCTAssertEqual(app.writes.count, 2)
        }
    }

    func testAnOvertakenWriteToAStaleElementIsNotRefreshed() {
        let generations = LockedWindowGenerationMap()
        let overtaken = request(1, generation: generations.nextSampleGeneration(for: 1))
        _ = generations.nextSampleGeneration(for: 1)
        var writes = 0
        let result = applyFrameWriteRequest(
            overtaken, pid: pid, generations: generations,
            writeFrame: { _, _, _, components, verify in
                writes += 1
                XCTAssertFalse(verify)
                return AXFrameWriteResult(
                    observedFrame: nil, writeOrder: .sizeThenPosition, sizeError: .success,
                    positionError: .invalidUIElement, failureReason: .staleElement, components: components
                )
            },
            refreshWindow: { _, _ in
                XCTFail("The newer sample owns the refresh")
                return nil
            }
        )

        XCTAssertEqual(writes, 1)
        XCTAssertEqual(result.writeResult.failureReason, .cancelled)
        XCTAssertTrue(result.didAttemptWrite)
    }

    func testOnlyATickLeavesTheDrainBeforeItValid() throws {
        for isSample in [true, false] {
            let delivery = AppAXFrameDelivery()
            defer { delivery.shutdown() }
            let ledger = AXFrameApplicationLedger()
            let first = try prepare(ledger, x: 10, verify: false)
            let drain = try XCTUnwrap(delivery.enqueueFrames([first], callbackGeneration: 0) { _ in }.drain)
            let next = try prepare(ledger, x: 30, verify: !isSample)
            XCTAssertEqual(next.isAnimationSample, isSample)
            XCTAssertNil(delivery.enqueueFrames([next], callbackGeneration: 0) { _ in }.drain)
            XCTAssertEqual(executed(drain, delivery: delivery), [isSample])
        }
    }

    func testATickThatInheritsAPendingVerifiedWriteStaysASample() throws {
        let delivery = AppAXFrameDelivery()
        defer { delivery.shutdown() }
        let ledger = AXFrameApplicationLedger()
        let settled = try prepare(ledger, x: 10, verify: true)
        let drain = try XCTUnwrap(delivery.enqueueFrames([settled], callbackGeneration: 0) { _ in }.drain)
        let tick = try prepare(ledger, x: 30, verify: false)
        XCTAssertTrue(tick.verify)
        XCTAssertTrue(tick.isAnimationSample)
        _ = delivery.enqueueFrames([tick], callbackGeneration: 0) { _ in }

        XCTAssertEqual(executed(drain, delivery: delivery), [true])
    }

    func testAnOvertakenTickIsSkippedOnceItsWindowIsSuppressedThenRevealed() throws {
        let delivery = AppAXFrameDelivery()
        defer { delivery.shutdown() }
        let ledger = AXFrameApplicationLedger()
        let first = try prepare(ledger, x: 10, verify: false)
        let drain = try XCTUnwrap(delivery.enqueueFrames([first], callbackGeneration: 0) { _ in }.drain)
        delivery.cancelFrameJob(for: first.windowId)
        delivery.suppressFrameWrite(for: first.windowId)
        delivery.unsuppressFrameWrite(for: first.windowId)
        let revealed = try prepare(ledger, x: 30, verify: false)
        _ = delivery.enqueueFrames([revealed], callbackGeneration: 0) { _ in }

        XCTAssertEqual(executed(drain, delivery: delivery), [false])
    }

    private func prepare(
        _ ledger: AXFrameApplicationLedger, x: CGFloat, verify: Bool
    ) throws -> AXFrameApplicationRequest {
        try XCTUnwrap(ledger.prepareFrameApplication(
            .init(pid: pid, window: window(1), frame: CGRect(x: x, y: 20, width: 300, height: 200)),
            isRetry: false, verify: verify, terminalObserver: nil
        ).request)
    }

    private func executed(_ drain: AppAXFrameMailbox.Drain, delivery: AppAXFrameDelivery) -> [Bool] {
        delivery.writer(trace: trace).execute(
            drain.items.span, axApp: AppAXEnhancedUISession(AXUIElementCreateApplication(pid)), isCancelled: { false }
        ).map(\.didAttemptWrite)
    }

    private func execute(
        _ requests: [AppAXFrameWriteRequest],
        generations: LockedWindowGenerationMap,
        app: RecordingApp
    ) -> [AXFrameApplyResult] {
        LockedEnhancedUIStateMap.shared.store(false, for: pid)
        defer { LockedEnhancedUIStateMap.shared.invalidate(pid) }
        let items = requests.enumerated().map {
            AppAXFrameMailbox.Item(submissionId: 1, index: $0.offset, request: $0.element, enqueuedAt: nil)
        }
        return AppAXFrameBatchWriter(
            generations: generations, suppression: nil, hardSuppression: nil,
            trace: trace, messenger: app.messenger()
        ).execute(items.span, axApp: AppAXEnhancedUISession(AXUIElementCreateApplication(pid)), isCancelled: { false })
    }

    private var trace: AppAXFrameWriteTrace {
        .init(context: .init(pid: pid, callbackGeneration: 0), bundleId: nil, lane: .ordinary, drainId: 1)
    }

    private func window(_ windowId: Int) -> AXWindowRef {
        AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId)
    }

    private func request(_ windowId: Int, hint: CGRect? = nil, generation: UInt64) -> AppAXFrameWriteRequest {
        AppAXFrameWriteRequest(
            requestId: UInt64(windowId), pid: pid, windowId: windowId, expectedWindow: window(windowId),
            frame: frame, currentFrameHint: hint ?? frame.offsetBy(dx: -20, dy: 0),
            generation: generation, verify: true
        )
    }
}

private final class RecordingApp: Sendable {
    private let state = Mutex((writes: [String](), frameReads: 0))

    var writes: [String] {
        state.withLock { $0.writes }
    }

    var frameReads: Int {
        state.withLock { $0.frameReads }
    }

    func messenger() -> AXFrameMessenger {
        AXFrameMessenger(
            timeout: nil,
            setTimeout: { _, _ in },
            writeAttribute: { _, attribute, _ in
                self.state.withLock { $0.writes.append(attribute as String) }
                return .success
            },
            copyAttribute: { _, _ in (.attributeUnsupported, nil) },
            readFrame: { _ in
                self.state.withLock { $0.frameReads += 1 }
                return nil
            }
        )
    }
}
