// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

@MainActor
final class DeadlineWheelTests: XCTestCase {
    private final class ExpiryRecordingSink: EventIntakeSink {
        var expired: [(intentId: IntentID, generation: UInt64)] = []

        func handleIntakeEvent(_ stamped: StampedIntakeEvent) {
            guard case let .intentExpired(intentId, generation) = stamped.event else { return }
            expired.append((intentId, generation))
        }
    }

    func testStaleSleepCompletionDoesNotDisarmReplacementTimerTask() async {
        let intake = EventIntake()
        let sink = ExpiryRecordingSink()
        intake.open(sink: sink)
        defer { intake.close() }

        let start = ContinuousClock().now
        var now = start
        let wheel = DeadlineWheel()
        wheel.clock = { now }
        defer { wheel.stop() }

        var sleepCalls: [ContinuousClock.Instant] = []
        var continuations: [CheckedContinuation<Void, Never>] = []
        wheel.sleepUntil = { deadline in
            sleepCalls.append(deadline)
            await withCheckedContinuation { continuation in
                continuations.append(continuation)
            }
        }

        let firstDeadline = start + .seconds(1)
        let secondDeadline = start + .milliseconds(500)
        _ = wheel.schedule(intentId: 1, deadline: firstDeadline)
        await Task.yield()
        XCTAssertEqual(sleepCalls, [firstDeadline])
        XCTAssertEqual(continuations.count, 1)

        _ = wheel.schedule(intentId: 2, deadline: secondDeadline)
        await Task.yield()
        XCTAssertEqual(sleepCalls, [firstDeadline, secondDeadline])
        XCTAssertEqual(continuations.count, 2)

        now = secondDeadline
        continuations[0].resume()
        await Task.yield()
        intake.drainNow()
        XCTAssertTrue(sink.expired.isEmpty)

        continuations[1].resume()
        await Task.yield()
        intake.drainNow()
        XCTAssertEqual(sink.expired.map(\.intentId), [2])
    }

    func testCancelingNonEarliestDeadlineDoesNotRearmEarliestTimerTask() async {
        let start = ContinuousClock().now
        let wheel = DeadlineWheel()
        wheel.clock = { start }
        defer { wheel.stop() }

        var sleepCount = 0
        var continuations: [CheckedContinuation<Void, Error>] = []
        wheel.sleepUntil = { _ in
            sleepCount += 1
            try await withCheckedThrowingContinuation { continuation in
                continuations.append(continuation)
            }
        }
        defer {
            for continuation in continuations {
                continuation.resume(throwing: CancellationError())
            }
        }

        _ = wheel.schedule(intentId: 1, deadline: start + .seconds(1))
        await Task.yield()
        XCTAssertEqual(sleepCount, 1)
        XCTAssertEqual(continuations.count, 1)

        _ = wheel.schedule(intentId: 2, deadline: start + .seconds(5))
        await Task.yield()
        XCTAssertEqual(sleepCount, 1)
        XCTAssertEqual(continuations.count, 1)

        wheel.cancel(intentId: 2)
        await Task.yield()
        XCTAssertEqual(sleepCount, 1)
        XCTAssertEqual(continuations.count, 1)
    }

    func testNegativeDurationClampsToCurrentClockInstant() {
        let intake = EventIntake()
        let sink = ExpiryRecordingSink()
        intake.open(sink: sink)
        defer { intake.close() }

        let start = ContinuousClock().now
        let wheel = DeadlineWheel()
        wheel.clock = { start }
        wheel.sleepUntil = { _ in throw CancellationError() }
        defer { wheel.stop() }

        let generation = wheel.schedule(intentId: 42, after: .seconds(-5))
        wheel.tick()
        intake.drainNow()

        XCTAssertEqual(sink.expired.map(\.intentId), [42])
        XCTAssertEqual(sink.expired.map(\.generation), [generation])
        XCTAssertTrue(wheel.consumeExpiration(intentId: 42, generation: generation))
    }

    func testLateTimerCannotExpireAnIntentOnAnotherController() {
        let oldIntake = EventIntake()
        let sink = ExpiryRecordingSink()
        oldIntake.open(sink: sink)
        let old = DeadlineWheel(intake: oldIntake)
        old.sleepUntil = { _ in throw CancellationError() }
        defer { old.stop() }
        let generation = old.schedule(intentId: 1, after: .zero)
        oldIntake.close()

        let newIntake = EventIntake()
        newIntake.open(sink: sink)
        defer { newIntake.close() }
        let current = DeadlineWheel(intake: newIntake)
        current.sleepUntil = { _ in throw CancellationError() }
        defer { current.stop() }
        let currentGeneration = current.schedule(intentId: 1, after: .zero)
        XCTAssertEqual(generation, currentGeneration)

        old.tick()
        newIntake.drainNow()
        XCTAssertTrue(sink.expired.isEmpty)
        XCTAssertFalse(old.consumeExpiration(intentId: 1, generation: generation))

        current.tick()
        newIntake.drainNow()
        XCTAssertEqual(sink.expired.map(\.intentId), [1])
        XCTAssertTrue(current.consumeExpiration(intentId: 1, generation: currentGeneration))
    }

    func testTickClearsGenerationWhenEventIntakeIsClosed() {
        let start = ContinuousClock().now
        let wheel = DeadlineWheel()
        wheel.clock = { start }
        wheel.sleepUntil = { _ in throw CancellationError() }
        defer { wheel.stop() }

        let generation = wheel.schedule(intentId: 7, deadline: start)
        wheel.tick()

        XCTAssertFalse(wheel.consumeExpiration(intentId: 7, generation: generation))
    }

    func testFailedSleepClearsArmedDeadlineSoSameDeadlineRearmsLater() async {
        let start = ContinuousClock().now
        let wheel = DeadlineWheel()
        wheel.clock = { start }
        defer { wheel.stop() }

        var sleepCount = 0
        wheel.sleepUntil = { _ in
            sleepCount += 1
            throw CancellationError()
        }

        let deadline = start + .seconds(2)
        _ = wheel.schedule(intentId: 1, deadline: deadline)
        await Task.yield()
        XCTAssertEqual(sleepCount, 1)

        _ = wheel.schedule(intentId: 2, deadline: deadline)
        await Task.yield()
        XCTAssertEqual(sleepCount, 2)
    }
}
