// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
@testable import OmniWM
import os
import XCTest

final class ThreadSchedulingTests: XCTestCase {
    private struct Observation: Sendable {
        let result: Int32
        let before: ThreadScheduling?
        let after: ThreadScheduling?
    }

    func testRequestRaisesEveryLowerClassAndKeepsThePriority() throws {
        for qos in [QualityOfService.background, .utility, .default, .userInitiated, .userInteractive] {
            let observation = try observeRequest(from: qos)
            let before = try XCTUnwrap(observation.before)
            let after = try XCTUnwrap(observation.after)

            XCTAssertEqual(observation.result, 0)
            XCTAssertEqual(after.requestedQoS, "user-interactive")
            XCTAssertGreaterThanOrEqual(after.basePriority, before.basePriority)
        }
    }

    func testCurrentReportsTheRequestedClassOfTheCallingThread() throws {
        XCTAssertEqual(try observeRequest(from: .utility).before?.requestedQoS, "utility")
        XCTAssertEqual(try observeRequest(from: .userInitiated).before?.requestedQoS, "user-initiated")
    }

    func testOnlyAPriorityBelowOrdinaryProcessesCountsAsThrottled() {
        func isThrottled(_ basePriority: Int) -> Bool {
            ThreadScheduling(basePriority: basePriority, requestedQoS: "user-interactive").isThrottled
        }
        XCTAssertTrue(isThrottled(4))
        XCTAssertTrue(isThrottled(20))
        XCTAssertFalse(isThrottled(31))
        XCTAssertFalse(isThrottled(37))
        XCTAssertFalse(isThrottled(46))
    }

    private func observeRequest(from qos: QualityOfService) throws -> Observation {
        let observed = OSAllocatedUnfairLock<Observation?>(initialState: nil)
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            let before = ThreadScheduling.current()
            let result = ThreadScheduling.raiseCurrentThreadToUserInteractive()
            let observation = Observation(result: result, before: before, after: ThreadScheduling.current())
            observed.withLock { $0 = observation }
            finished.signal()
        }
        thread.qualityOfService = qos
        thread.start()
        XCTAssertEqual(finished.wait(timeout: .now() + 30), .success)
        return try XCTUnwrap(observed.withLock { $0 })
    }
}
