// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import Synchronization
import XCTest

// A fake clock: each sleeper records its interval and waits until the test steps the clock.
private actor StepClock {
    private(set) var requests: [Duration] = []
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    private var watchers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func sleep(_ interval: Duration) async {
        requests.append(interval)
        let ready = watchers.filter { requests.count >= $0.count }
        watchers.removeAll { requests.count >= $0.count }
        for watcher in ready { watcher.continuation.resume() }
        await withCheckedContinuation { sleepers.append($0) }
    }

    func waitForRequests(_ count: Int) async {
        if requests.count >= count { return }
        await withCheckedContinuation { watchers.append((count, $0)) }
    }

    func step() {
        guard !sleepers.isEmpty else { return }
        sleepers.removeFirst().resume()
    }

    func releaseAll() {
        let pending = sleepers
        sleepers = []
        for sleeper in pending { sleeper.resume() }
    }
}

@MainActor
final class AccessibilityPermissionMonitorTests: XCTestCase {
    func testPollSlowsDownWhileGrantedAndSpeedsUpWhileRevoked() async {
        let clock = StepClock()
        let trusted = Mutex(true)
        let monitor = AccessibilityPermissionMonitor(
            isTrusted: { trusted.withLock { $0 } },
            sleep: { await clock.sleep($0) },
            observesSystemNotifications: false
        )
        XCTAssertTrue(monitor.isGranted)

        await clock.waitForRequests(1)
        trusted.withLock { $0 = false }
        await clock.step()
        await clock.waitForRequests(2)
        XCTAssertFalse(monitor.isGranted)

        trusted.withLock { $0 = true }
        await clock.step()
        await clock.waitForRequests(3)
        XCTAssertTrue(monitor.isGranted)

        let requests = await clock.requests
        XCTAssertEqual(requests, [.seconds(10), .seconds(1), .seconds(10)])
        await clock.releaseAll()
    }

    func testDeniedPermissionPollsEverySecondUntilGranted() async {
        let clock = StepClock()
        let trusted = Mutex(false)
        let monitor = AccessibilityPermissionMonitor(
            isTrusted: { trusted.withLock { $0 } },
            sleep: { await clock.sleep($0) },
            observesSystemNotifications: false
        )
        XCTAssertFalse(monitor.isGranted)

        await clock.waitForRequests(1)
        await clock.step()
        await clock.waitForRequests(2)
        trusted.withLock { $0 = true }
        await clock.step()
        await clock.waitForRequests(3)

        XCTAssertTrue(monitor.isGranted)
        let requests = await clock.requests
        XCTAssertEqual(requests, [.seconds(1), .seconds(1), .seconds(10)])
        await clock.releaseAll()
    }

    func testRefreshReadsTheTrustStateAtOnce() async {
        let clock = StepClock()
        let trusted = Mutex(true)
        let monitor = AccessibilityPermissionMonitor(
            isTrusted: { trusted.withLock { $0 } },
            sleep: { await clock.sleep($0) },
            observesSystemNotifications: false
        )
        var updates = monitor.stream(initial: false).makeAsyncIterator()

        trusted.withLock { $0 = false }
        monitor.refresh()

        XCTAssertFalse(monitor.isGranted)
        let update = await updates.next()
        XCTAssertEqual(update, false)
        await clock.releaseAll()
    }
}
