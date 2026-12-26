// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class AXPendingFrameCoalescenceTests: XCTestCase {
    func testLateObserverCreatesRequestThenMatchingObserverSharesItsSettlement() throws {
        let ledger = AXFrameApplicationLedger()
        let pid: pid_t = 764_904
        let window = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: 764_905)
        let target = AXFrameApplicationTarget(
            pid: pid,
            window: window,
            frame: CGRect(x: 10, y: 20, width: 300, height: 200)
        )
        let first = ledger.prepareFrameApplication(target, isRetry: false, terminalObserver: nil)
        let firstRequest = try XCTUnwrap(first.request)
        var delivered: [(String, AXFrameApplyResult)] = []
        let observed = ledger.prepareFrameApplication(target, isRetry: false) {
            delivered.append(("first", $0))
        }
        let observedRequest = try XCTUnwrap(observed.request)
        XCTAssertNotEqual(observedRequest.requestId, firstRequest.requestId)
        XCTAssertTrue(observed.deliveries.isEmpty)
        let coalesced = ledger.prepareFrameApplication(target, isRetry: false) {
            delivered.append(("second", $0))
        }
        XCTAssertNil(coalesced.request)
        XCTAssertFalse(coalesced.shouldCancelPendingRetry)
        XCTAssertTrue(coalesced.deliveries.isEmpty)
        XCTAssertTrue(delivered.isEmpty)
        let cancelled = ledger.cancelFrameJob(windowId: window.windowId)
        XCTAssertEqual(cancelled.count, 1)
        for delivery in cancelled {
            delivery.deliver()
        }
        XCTAssertEqual(delivered.map(\.0), ["first", "second"])
        XCTAssertEqual(delivered.map(\.1.requestId), [observedRequest.requestId, observedRequest.requestId])
        XCTAssertEqual(delivered.map(\.1.targetFrame), [target.frame, target.frame])
        XCTAssertEqual(delivered.map(\.1.writeResult.failureReason), [.cancelled, .cancelled])
        XCTAssertFalse(ledger.hasPendingFrameWrite(for: window.windowId))
    }

    func testTicksReturnToPositionWritesOnceTheSupersededSizeWriteSucceeded() throws {
        let scene = Scene()
        let settled = try XCTUnwrap(scene.settle(at: scene.frame.offsetBy(dx: 10, dy: 0)))
        let tick = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 20, dy: 0)))
        XCTAssertEqual(tick.components, .all)
        XCTAssertTrue(tick.verify)

        scene.deliverSuperseded(settled)

        XCTAssertNil(scene.settle(at: tick.frame))
        let nextTick = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 40, dy: 0)))
        XCTAssertEqual(nextTick.components, .position)
        XCTAssertFalse(nextTick.verify)

        let finalWrite = try XCTUnwrap(scene.settle(at: nextTick.frame))
        XCTAssertEqual(finalWrite.components, .all)
        XCTAssertTrue(finalWrite.verify)
    }

    func testInFlightFullWriteStillSettlesAfterItsPredecessorWroteTheSize() throws {
        let scene = Scene()
        let settled = try XCTUnwrap(scene.settle(at: scene.frame.offsetBy(dx: 10, dy: 0)))
        let tick = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 20, dy: 0)))
        scene.deliverSuperseded(settled)

        let outcome = scene.ledger.handleFrameApplyResults([
            scene.result(for: tick, write: scene.write(for: tick))
        ])

        XCTAssertTrue(outcome.retries.isEmpty)
        XCTAssertFalse(scene.ledger.hasPendingFrameWrite(for: scene.window.windowId))
        XCTAssertEqual(scene.ledger.lastAppliedFrame(for: scene.window.windowId), tick.frame)
    }

    func testAResizeStaysVerifiedUntilATickRestoresTheTrustedSize() throws {
        let scene = Scene()
        let windowId = scene.window.windowId
        let settled = try XCTUnwrap(scene.settle(at: scene.resizedFrame))
        _ = scene.tick(at: scene.resizedFrame.offsetBy(dx: 20, dy: 0))
        scene.deliverSuperseded(settled)
        XCTAssertEqual(scene.ledger.trustedVerifiedSize(for: windowId), scene.frame.size)

        let resizeTick = try XCTUnwrap(scene.tick(at: scene.resizedFrame.offsetBy(dx: 40, dy: 0)))
        XCTAssertEqual(resizeTick.components, .all)
        XCTAssertTrue(resizeTick.verify)

        _ = scene.ledger.handleFrameApplyResults([
            scene.result(for: resizeTick, write: scene.write(for: resizeTick))
        ])
        XCTAssertEqual(scene.ledger.trustedVerifiedSize(for: windowId), scene.resizedFrame.size)

        let moveTick = try XCTUnwrap(scene.tick(at: scene.resizedFrame.offsetBy(dx: 60, dy: 0)))
        XCTAssertEqual(moveTick.components, .position)
        XCTAssertFalse(moveTick.verify)
    }

    func testTicksKeepTheFullWriteUntilTheWantedSizeWasWritten() throws {
        let scene = Scene()
        let cases: [(String, CGRect, AXFrameWriteFailureReason?)] = [
            ("size setter failed", scene.frame.offsetBy(dx: 10, dy: 0), .sizeWriteFailed(.failure)),
            ("another size was written", scene.resizedFrame, nil)
        ]
        for (label, settledFrame, failure) in cases {
            let scene = Scene()
            let settled = try XCTUnwrap(scene.settle(at: settledFrame), label)
            _ = scene.tick(at: scene.frame.offsetBy(dx: 20, dy: 0))
            scene.deliverSuperseded(settled, failure: failure)

            let nextTick = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 40, dy: 0)), label)
            XCTAssertEqual(nextTick.components, .all, label)
            XCTAssertTrue(nextTick.verify, label)
        }
    }

    func testReturningToTheTrustedSizeAfterASupersededResizeKeepsTheSizeWrite() throws {
        let scene = Scene()
        let settled = try XCTUnwrap(scene.settle(at: scene.resizedFrame))
        _ = scene.tick(at: scene.resizedFrame.offsetBy(dx: 20, dy: 0))
        scene.deliverSuperseded(settled)

        let returning = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 40, dy: 0)))
        XCTAssertEqual(returning.components, .all)
        XCTAssertTrue(returning.verify)
    }

    func testARevealedWindowWritesItsSizeOnceDuringAScroll() throws {
        let scene = Scene(isApplied: false)
        let windowId = scene.window.windowId
        let first = try XCTUnwrap(scene.tick(at: scene.frame))
        XCTAssertEqual(first.components, .all)
        XCTAssertFalse(first.verify)
        scene.deliver(first)
        XCTAssertNil(scene.ledger.trustedVerifiedSize(for: windowId))
        XCTAssertFalse(scene.manager.hasVerifiedSize(for: windowId, targetFrame: scene.frame))

        for step in 1 ... 3 {
            let tick = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: CGFloat(step) * 20, dy: 0)))
            XCTAssertEqual(tick.components, .position)
            scene.deliver(tick)
        }

        let resize = try XCTUnwrap(scene.tick(at: scene.resizedFrame.offsetBy(dx: 100, dy: 0)))
        XCTAssertEqual(resize.components, .all)
        XCTAssertEqual(
            scene.manager.animationFrameComponents(for: windowId, targetFrame: scene.frame), .all
        )

        let settled = try XCTUnwrap(scene.settle(at: scene.resizedFrame.offsetBy(dx: 120, dy: 0)))
        XCTAssertEqual(settled.components, .all)
        XCTAssertTrue(settled.verify)
    }

    func testAnOvertakenRevealWriteCountsAsTheSizeWrite() throws {
        let scene = Scene(isApplied: false)
        let first = try XCTUnwrap(scene.tick(at: scene.frame))
        let second = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 20, dy: 0)))
        XCTAssertEqual(second.components, .all)

        scene.deliverSuperseded(first)

        let third = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 40, dy: 0)))
        XCTAssertEqual(third.components, .position)
        XCTAssertNil(scene.ledger.trustedVerifiedSize(for: scene.window.windowId))
    }

    func testAnOvertakenWriteWithAContradictoryReadbackStillNeedsAResize() throws {
        let scene = Scene(isApplied: false)
        let first = try XCTUnwrap(scene.settle(at: scene.frame))
        _ = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 20, dy: 0)))
        let mismatch = AXFrameWriteResult(
            observedFrame: scene.resizedFrame,
            writeOrder: .sizeThenPosition,
            sizeError: .success,
            positionError: .success,
            failureReason: .verificationMismatch
        )

        _ = scene.ledger.handleFrameApplyResults([scene.result(for: first, write: mismatch)])

        XCTAssertNil(scene.ledger.animationSize(for: scene.window.windowId))
        let tick = try XCTUnwrap(scene.tick(at: scene.frame.offsetBy(dx: 40, dy: 0)))
        XCTAssertEqual(tick.components, .all)
        XCTAssertTrue(tick.verify)
    }

    func testAnInvalidatedWindowWritesItsSizeAgain() throws {
        let scene = Scene(isApplied: false)
        scene.deliver(try XCTUnwrap(scene.tick(at: scene.frame)))
        let moved = scene.frame.offsetBy(dx: 20, dy: 0)
        let windowId = scene.window.windowId
        XCTAssertEqual(scene.manager.animationFrameComponents(for: windowId, targetFrame: moved), .position)

        scene.manager.invalidateAppliedFrame(for: windowId)

        XCTAssertEqual(scene.manager.animationFrameComponents(for: windowId, targetFrame: moved), .all)
    }

    func testARelayoutDuringAScrollKeepsOnlyTheSizeWritesThatItNeeds() throws {
        let scene = Scene()
        let token = WindowToken(pid: 764_904, windowId: scene.window.windowId)
        let moved = scene.frame.offsetBy(dx: 20, dy: 0)
        let change = LayoutFrameChange(token: token, frame: moved, forceApply: false)

        let position = scene.manager.movingRelayoutFrameChange(change)
        XCTAssertEqual(position.components, .position)
        XCTAssertEqual(position.frame, moved)

        let fullWrites: [(String, LayoutFrameChange)] = [
            ("resized", change.writing(scene.resizedFrame, components: .all)),
            ("forced", LayoutFrameChange(token: token, frame: moved, forceApply: true)),
            ("terminal", LayoutFrameChange(
                token: token, frame: moved, forceApply: false, allowsTerminalRecovery: true
            )),
            ("width recheck", LayoutFrameChange(
                token: token, frame: moved, forceApply: false, widthPresetGeneration: .next()
            ))
        ]
        for (label, change) in fullWrites {
            XCTAssertEqual(scene.manager.movingRelayoutFrameChange(change).components, .all, label)
        }

        scene.manager.forceApplyNextFrame(for: token.windowId)
        XCTAssertEqual(scene.manager.movingRelayoutFrameChange(change).components, .all)
    }

    func testARelayoutDuringAScrollStillVerifiesASizeThatWasOnlyAccepted() throws {
        let scene = Scene(isApplied: false)
        scene.deliver(try XCTUnwrap(scene.tick(at: scene.frame)))
        let moved = LayoutFrameChange(
            token: WindowToken(pid: 764_904, windowId: scene.window.windowId),
            frame: scene.frame.offsetBy(dx: 20, dy: 0),
            forceApply: false
        )

        XCTAssertEqual(scene.manager.animationFrameChange(moved).components, .position)
        XCTAssertEqual(scene.manager.movingRelayoutFrameChange(moved).components, .all)
    }

    func testWorkerReportsTheWriteThatWasSupersededDuringItsCall() throws {
        let scene = Scene()
        let settled = try XCTUnwrap(scene.settle(at: scene.frame.offsetBy(dx: 10, dy: 0)))
        let generations = LockedWindowGenerationMap()
        let request = AppAXFrameWriteRequest(
            requestId: settled.requestId,
            pid: settled.pid,
            windowId: settled.windowId,
            expectedWindow: settled.expectedWindow,
            frame: settled.frame,
            currentFrameHint: settled.currentFrameHint,
            components: settled.components,
            generation: generations.nextGeneration(for: settled.windowId),
            verify: settled.verify
        )

        let result = applyFrameWriteRequest(
            request,
            pid: settled.pid,
            generations: generations,
            writeFrame: { _, _, _, _, _ in
                _ = generations.nextGeneration(for: settled.windowId)
                return scene.write(for: settled)
            }
        )

        XCTAssertEqual(result.writeResult.failureReason, .cancelled)
        XCTAssertEqual(result.attemptedWriteResult, scene.write(for: settled))
        XCTAssertEqual(result.rekeyed(to: 764_907).attemptedWriteResult, scene.write(for: settled))
        XCTAssertNil(result.confirmedFrame)
    }

    @MainActor
    private struct Scene {
        let manager = AXManager()
        let window = AXWindowRef(element: AXUIElementCreateApplication(764_904), windowId: 764_906)
        let frame = CGRect(x: 10, y: 20, width: 300, height: 200)
        let resizedFrame = CGRect(x: 20, y: 20, width: 340, height: 200)

        init(isApplied: Bool = true) {
            if isApplied { ledger.confirmFrameWrite(for: window.windowId, frame: frame) }
        }

        var ledger: AXFrameApplicationLedger {
            manager.frameLedger
        }

        func settle(at frame: CGRect) -> AXFrameApplicationRequest? {
            request(at: frame, components: .all, verify: true)
        }

        func tick(at frame: CGRect) -> AXFrameApplicationRequest? {
            let components = manager.animationFrameComponents(for: window.windowId, targetFrame: frame)
            return request(at: frame, components: components, verify: false)
        }

        func deliver(_ request: AXFrameApplicationRequest) {
            _ = ledger.handleFrameApplyResults([result(for: request, write: write(for: request))])
        }

        func deliverSuperseded(
            _ request: AXFrameApplicationRequest,
            failure: AXFrameWriteFailureReason? = nil
        ) {
            _ = ledger.handleFrameApplyResults([
                result(
                    for: request,
                    write: .skipped(
                        targetFrame: request.frame,
                        currentFrameHint: request.currentFrameHint,
                        failureReason: .cancelled,
                        components: request.components
                    ),
                    superseded: write(for: request, failure: failure)
                )
            ])
        }

        func write(
            for request: AXFrameApplicationRequest,
            failure: AXFrameWriteFailureReason? = nil
        ) -> AXFrameWriteResult {
            AXFrameWriteResult(
                observedFrame: failure == nil && request.verify ? request.frame : nil,
                writeOrder: .sizeThenPosition,
                sizeError: failure == nil ? .success : .failure,
                positionError: .success,
                failureReason: failure,
                components: request.components
            )
        }

        func result(
            for request: AXFrameApplicationRequest,
            write: AXFrameWriteResult,
            superseded: AXFrameWriteResult? = nil
        ) -> AXFrameApplyResult {
            AXFrameApplyResult(
                requestId: request.requestId,
                pid: request.pid,
                windowId: request.windowId,
                expectedWindow: request.expectedWindow,
                targetFrame: request.frame,
                currentFrameHint: request.currentFrameHint,
                writeResult: write,
                didAttemptWrite: true,
                supersededWriteResult: superseded
            )
        }

        private func request(
            at frame: CGRect,
            components: AXFrameComponents,
            verify: Bool
        ) -> AXFrameApplicationRequest? {
            ledger.prepareFrameApplication(
                .init(pid: 764_904, window: window, frame: frame, components: components),
                isRetry: false,
                verify: verify,
                terminalObserver: nil
            ).request
        }
    }
}
