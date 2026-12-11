// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

@MainActor
final class ScreenCaptureStreamGateTests: XCTestCase {
    private final class Probe {
        var sent: [Int] = []
        var release: CheckedContinuation<Void, Never>?
        var stops = 0
        var drained = false
    }

    func testStartsBeyondTheLimitWaitForAnEarlierStart() async throws {
        let gate = ScreenCaptureStreamGate(maximumStartsInFlight: 1)
        let probe = Probe()
        let first = Task {
            try await gate.start {
                probe.sent.append(1)
                await withCheckedContinuation { probe.release = $0 }
            }
        }
        await settle { probe.release != nil }
        let second = Task { try await gate.start { probe.sent.append(2) } }
        await settle { false }
        XCTAssertEqual(probe.sent, [1])
        XCTAssertEqual(gate.pendingCalls, 1)

        probe.release?.resume()
        try await first.value
        try await second.value
        XCTAssertEqual(probe.sent, [1, 2])
        XCTAssertEqual(gate.pendingCalls, 0)
    }

    func testQueuedStartIsDroppedWhenItsTaskIsCancelled() async throws {
        let gate = ScreenCaptureStreamGate(maximumStartsInFlight: 1)
        let probe = Probe()
        let first = Task {
            try await gate.start { await withCheckedContinuation { probe.release = $0 } }
        }
        await settle { probe.release != nil }
        let queued = Task { try await gate.start { probe.sent.append(2) } }
        await settle { false }
        queued.cancel()
        do {
            try await queued.value
            XCTFail("A cancelled start reached replayd")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        probe.release?.resume()
        try await first.value
        XCTAssertTrue(probe.sent.isEmpty)
    }

    func testCloseWakesQueuedStartsImmediately() async throws {
        let gate = ScreenCaptureStreamGate(maximumStartsInFlight: 1)
        let probe = Probe()
        let first = Task {
            try await gate.start { await withCheckedContinuation { probe.release = $0 } }
        }
        await settle { probe.release != nil }
        let queued = Task { try await gate.start { probe.sent.append(2) } }
        await settle { false }
        gate.close()
        do {
            try await queued.value
            XCTFail("A queued start reached replayd after close")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        probe.release?.resume()
        try await first.value
        XCTAssertTrue(probe.sent.isEmpty)
    }

    func testCloseStopsRegisteredStreamsAndRefusesLaterStarts() async {
        let gate = ScreenCaptureStreamGate()
        let probe = Probe()
        gate.register(probe) { probe.stops += 1 }
        gate.close()
        XCTAssertEqual(probe.stops, 1)
        XCTAssertEqual(gate.runningCount, 0)
        do {
            try await gate.start { probe.sent.append(1) }
            XCTFail("A closed gate sent a start")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(probe.sent.isEmpty)
    }

    func testDrainWaitsForPendingCallsAndStopsWaitingAtTheTimeout() async {
        let gate = ScreenCaptureStreamGate()
        let probe = Probe()
        gate.beginCall()
        let drain = Task {
            await gate.closeAndDrain(timeout: .seconds(30))
            probe.drained = true
        }
        await settle { false }
        XCTAssertFalse(probe.drained)
        gate.endCall()
        await drain.value
        XCTAssertTrue(probe.drained)

        let stuck = ScreenCaptureStreamGate()
        stuck.beginCall()
        await stuck.closeAndDrain(timeout: .milliseconds(10))
        XCTAssertEqual(stuck.pendingCalls, 1)
        XCTAssertTrue(stuck.isClosed)
    }

    func testDrainWaitsForACallThatStartsAsAnotherEnds() async {
        let gate = ScreenCaptureStreamGate()
        let probe = Probe()
        gate.beginCall()
        let drain = Task {
            await gate.closeAndDrain(timeout: .seconds(30))
            probe.drained = true
        }
        await settle { false }
        gate.endCall()
        gate.beginCall()
        await settle { false }
        XCTAssertFalse(probe.drained)
        gate.endCall()
        await drain.value
        XCTAssertTrue(probe.drained)
    }

    func testReleasedStreamsLeaveTheRegistry() {
        let gate = ScreenCaptureStreamGate()
        let probe = Probe()
        do {
            let stream = Probe()
            gate.register(stream) { probe.stops += 1 }
            withExtendedLifetime(stream) { XCTAssertEqual(gate.runningCount, 1) }
        }
        XCTAssertEqual(gate.runningCount, 0)
        gate.close()
        XCTAssertEqual(probe.stops, 0)
    }

    private func settle(until condition: () -> Bool) async {
        var turns = 0
        while !condition(), turns < 200 {
            await Task.yield()
            turns += 1
        }
    }
}
