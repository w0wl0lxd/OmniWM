// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class WindowRuleReevaluationShutdownTests: XCTestCase {
    private static let motionObservationInterval: TimeInterval = 0.2

    func testSupersedingRunRetainsOutstandingWindowAndPIDTargets() async {
        let firstTargets: Set<WindowRuleReevaluationTarget> = [
            .window(WindowToken(pid: 696_301, windowId: 696_302)),
            .window(WindowToken(pid: 696_301, windowId: 696_303)),
            .pid(696_304)
        ]
        let nextTarget = WindowRuleReevaluationTarget.window(WindowToken(pid: 696_305, windowId: 696_306))
        let finalTarget = WindowRuleReevaluationTarget.pid(696_307)
        let controller = WindowAdmissionTestSupport.controller(prefix: "RuleSupersession")
        defer { controller.serviceLifecycleManager.stop() }
        let firstStarted = expectation(description: "First evaluation suspended")
        let firstFinished = expectation(description: "Cancelled evaluation returned")
        let successorFinished = expectation(description: "Successor evaluated all outstanding targets")
        let finalFinished = expectation(description: "Completed targets cleared")
        let gate = LifecycleQueryGate()
        defer { gate.resume() }
        var runs = 0
        let scheduler = WindowRuleReevaluationScheduler(controller: controller) { _, targets, _ in
            runs += 1
            switch runs {
            case 1:
                XCTAssertEqual(targets, firstTargets)
                firstStarted.fulfill()
                _ = await gate.wait()
                XCTAssertTrue(Task.isCancelled)
                firstFinished.fulfill()
            case 2:
                XCTAssertEqual(targets, firstTargets.union([nextTarget]))
                successorFinished.fulfill()
            case 3:
                XCTAssertEqual(targets, [finalTarget])
                finalFinished.fulfill()
            default:
                XCTFail("Unexpected evaluation")
            }
            return WindowRuleReevaluationOutcome(
                resolvedAnyTarget: true, evaluatedAnyWindow: true,
                relayoutNeeded: false, stale: Task.isCancelled
            )
        }
        defer { scheduler.reset() }
        scheduler.schedule(targets: firstTargets)
        await fulfillment(of: [firstStarted], timeout: failureBound)
        scheduler.schedule(targets: [nextTarget])
        await fulfillment(of: [successorFinished], timeout: failureBound)
        gate.resume()
        await fulfillment(of: [firstFinished], timeout: failureBound)
        scheduler.schedule(targets: [finalTarget])
        await fulfillment(of: [finalFinished], timeout: failureBound)
        XCTAssertEqual(runs, 3)
    }

    func testResetCancelsReevaluationAlreadyAwaitingNativeFacts() async {
        let controller = WindowAdmissionTestSupport.controller(prefix: "RuleShutdown")
        defer { controller.serviceLifecycleManager.stop() }
        let started = expectation(description: "Rule evaluation waiting for native facts")
        let finished = expectation(description: "Cancelled evaluation observes reset")
        let replacementFinished = expectation(description: "Reset discards old targets")
        var release: CheckedContinuation<Void, Never>?
        var cancelled = false
        let scheduler = WindowRuleReevaluationScheduler(controller: controller) { _, targets, _ in
            if targets.contains(.pid(696_302)) {
                XCTAssertEqual(targets, [.pid(696_302)])
                replacementFinished.fulfill()
                return WindowRuleReevaluationOutcome(
                    resolvedAnyTarget: true, evaluatedAnyWindow: false,
                    relayoutNeeded: false, stale: false
                )
            }
            await withCheckedContinuation { release = $0
                started.fulfill()
            }
            cancelled = Task.isCancelled
            finished.fulfill()
            return WindowRuleReevaluationOutcome(
                resolvedAnyTarget: false,
                evaluatedAnyWindow: false,
                relayoutNeeded: false,
                stale: true
            )
        }
        scheduler.schedule(targets: [.pid(696_301)])
        await fulfillment(of: [started], timeout: failureBound)
        scheduler.reset()
        release?.resume()
        await fulfillment(of: [finished], timeout: failureBound)
        XCTAssertTrue(cancelled)
        scheduler.schedule(targets: [.pid(696_302)])
        await fulfillment(of: [replacementFinished], timeout: failureBound)
        scheduler.reset()
    }

    func testWorkspaceSlidePostponesReevaluationUntilItEnds() async throws {
        try await assertPostponesReevaluation(
            prefix: "RuleSlide", clock: { [now = ContinuousClock.now] in now },
            start: { self.startSlide(in: $0) },
            stop: { $0.layoutRefreshController.workspaceSwipe.cancelAll(reason: "test") }
        )
    }

    func testColumnScrollPostponesReevaluationPastTheMaximumDelay() async throws {
        var now = ContinuousClock.now
        try await assertPostponesReevaluation(
            prefix: "RuleScroll",
            clock: {
                now += WindowRuleReevaluationScheduler.maximumMotionDelay
                return now
            },
            start: { $0.niriLayoutHandler.scrollAnimationByDisplay[696_321] = WorkspaceDescriptor.ID() },
            stop: { $0.niriLayoutHandler.scrollAnimationByDisplay.removeAll() }
        )
    }

    func testSlideThatNeverEndsCannotPostponeReevaluationPastTheMaximumDelay() async {
        let controller = WindowAdmissionTestSupport.controller(prefix: "RuleMotionLimit")
        defer { controller.serviceLifecycleManager.stop() }
        startSlide(in: controller)
        defer { controller.layoutRefreshController.workspaceSwipe.cancelAll(reason: "test") }
        let finished = expectation(description: "Evaluation at the deadline")
        let scheduler = WindowRuleReevaluationScheduler(controller: controller) { _, _, motion in
            XCTAssertEqual(motion, .columnScrolls)
            finished.fulfill()
            return Self.applied
        }
        var now = ContinuousClock.now
        scheduler.clock = {
            defer { now += WindowRuleReevaluationScheduler.maximumMotionDelay }
            return now
        }
        defer { scheduler.reset() }

        scheduler.schedule(targets: [.pid(696_322)])

        await fulfillment(of: [finished], timeout: failureBound)
    }

    func testStillPeriodRestartsTheMaximumDelayForTheNextSlide() async {
        let controller = WindowAdmissionTestSupport.controller(prefix: "RuleMotionRestart")
        defer { controller.serviceLifecycleManager.stop() }
        let swipe = controller.layoutRefreshController.workspaceSwipe
        defer { swipe.cancelAll(reason: "test") }
        let targets: Set<WindowRuleReevaluationTarget> = [.pid(696_323)]
        let postponed = expectation(description: "First slide sets the deadline")
        postponed.assertForOverFulfill = false
        let superseded = expectation(description: "A new title change supersedes the run after the first slide")
        let early = expectation(description: "No evaluation while the second slide moves")
        early.isInverted = true
        let finished = expectation(description: "Evaluation after the second slide")
        var now = ContinuousClock.now
        var isSliding = true
        var runs = 0
        weak var owner: WindowRuleReevaluationScheduler?
        let scheduler = WindowRuleReevaluationScheduler(controller: controller) { controller, _, _ in
            runs += 1
            if runs == 1 {
                self.startSlide(in: controller)
                isSliding = true
                now += WindowRuleReevaluationScheduler.maximumMotionDelay * 2
                owner?.schedule(targets: targets)
                superseded.fulfill()
            } else if isSliding {
                early.fulfill()
            } else {
                finished.fulfill()
            }
            return Self.applied
        }
        owner = scheduler
        scheduler.clock = {
            postponed.fulfill()
            return now
        }
        defer { scheduler.reset() }

        startSlide(in: controller)
        scheduler.schedule(targets: targets)
        await fulfillment(of: [postponed], timeout: failureBound)
        XCTAssertEqual(runs, 0)
        isSliding = false
        swipe.cancelAll(reason: "test")
        await fulfillment(of: [superseded], timeout: failureBound)
        await fulfillment(of: [early], timeout: Self.motionObservationInterval)
        isSliding = false
        swipe.cancelAll(reason: "test")

        await fulfillment(of: [finished], timeout: failureBound)
        XCTAssertEqual(runs, 2)
    }

    private static let applied = WindowRuleReevaluationOutcome(
        resolvedAnyTarget: true, evaluatedAnyWindow: true, relayoutNeeded: false, stale: false
    )

    private func assertPostponesReevaluation(
        prefix: String, clock: @escaping () -> ContinuousClock.Instant,
        start: (WMController) -> Void, stop: (WMController) -> Void
    ) async throws {
        let targets: Set<WindowRuleReevaluationTarget> = [
            .window(WindowToken(pid: 696_311, windowId: 696_312)), .pid(696_313)
        ]
        let controller = WindowAdmissionTestSupport.controller(prefix: prefix)
        defer { controller.serviceLifecycleManager.stop() }
        let early = expectation(description: "No evaluation during the animation")
        early.isInverted = true
        let finished = expectation(description: "Evaluation after the animation")
        var isMoving = true
        var runs = 0
        let scheduler = WindowRuleReevaluationScheduler(controller: controller) { _, received, motion in
            runs += 1
            if isMoving { early.fulfill() } else { finished.fulfill() }
            XCTAssertEqual(received, targets)
            XCTAssertEqual(motion, .anyAnimation)
            return Self.applied
        }
        scheduler.clock = clock
        defer { scheduler.reset() }
        start(controller)
        XCTAssertTrue(controller.layoutRefreshController.hasAnimationInMotion)

        scheduler.schedule(targets: targets)
        await fulfillment(of: [early], timeout: Self.motionObservationInterval)
        isMoving = false
        stop(controller)
        XCTAssertFalse(controller.layoutRefreshController.hasAnimationInMotion)

        await fulfillment(of: [finished], timeout: failureBound)
        XCTAssertEqual(runs, 1)
        XCTAssertTrue(scheduler.pendingWindowRuleReevaluationTargets.isEmpty)
    }

    private func startSlide(in controller: WMController) {
        controller.layoutRefreshController.workspaceSwipe.install(
            makeSlide(timestamp: controller.animationClock.now()), after: nil, tracksGesture: false
        )
    }

    private func makeSlide(timestamp: TimeInterval) -> WorkspaceSwipePresentation.Flight {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let monitor = Monitor(
            id: .init(displayId: 696_331), displayId: 696_331,
            frame: screen, visibleFrame: screen, hasNotch: false, name: "Rule slide fixture"
        )
        let destination = WorkspaceSwipePresentation.Workspace(id: WorkspaceDescriptor.ID(), items: [])
        return WorkspaceSwipePresentation.Flight(
            preparation: .init(
                monitor: monitor,
                frame: screen,
                source: .init(id: WorkspaceDescriptor.ID(), items: []),
                previous: nil,
                next: destination
            ),
            destination: destination, axis: .horizontal, cumulative: 1, isNext: true,
            timestamp: timestamp, recognitionMovement: nil
        )
    }
}
