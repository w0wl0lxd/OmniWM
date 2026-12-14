// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import OmniWM
import XCTest

final class AXTitleEventThrottleTests: XCTestCase {
    private static let interval: UInt64 = 250_000_000
    private static let millisecond: UInt64 = 1_000_000

    private let observerKey: UInt = 41

    private func throttle() -> AXTitleEventThrottle {
        AXTitleEventThrottle(intervalNanoseconds: Self.interval)
    }

    private func element(_ pid: pid_t) -> AXUIElement {
        AXUIElementCreateApplication(pid)
    }

    func testBurstOfOneHundredNotificationsMakesTwoDeliveries() {
        let throttle = throttle()
        let first = element(710_001)
        var deliveries = 0
        var armedTimers = 0
        var now: UInt64 = 1_000_000_000

        for index in 0 ..< 100 {
            // A new reference to the same element, as each AX callback delivers.
            switch throttle.admit(observerKey: observerKey, element: element(710_001), nowNanoseconds: now) {
            case .deliverNow:
                deliveries += 1
            case .armTimer:
                armedTimers += 1
            case .coalesced:
                break
            }
            now += Self.millisecond
            XCTAssertLessThan(now - 1_000_000_000, Self.interval, "burst \(index) must stay inside one interval")
        }
        XCTAssertEqual(deliveries, 1)
        XCTAssertEqual(armedTimers, 1)

        let key = AXTitleEventThrottle.key(observerKey: observerKey, element: first)
        let trailing = throttle.takePending(key: key, nowNanoseconds: 1_000_000_000 + Self.interval)
        XCTAssertNotNil(trailing)
        XCTAssertNil(throttle.takePending(key: key, nowNanoseconds: 1_000_000_000 + Self.interval))
        XCTAssertEqual(deliveries + (trailing == nil ? 0 : 1), 2)
    }

    func testTrailingDeliveryWaitsOnlyForTheRestOfTheInterval() {
        let throttle = throttle()
        let window = element(710_002)
        let start: UInt64 = 5_000_000_000

        XCTAssertEqual(throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: start), .deliverNow)
        XCTAssertEqual(
            throttle.admit(
                observerKey: observerKey, element: window, nowNanoseconds: start + 100 * Self.millisecond
            ),
            .armTimer(afterNanoseconds: 150 * Self.millisecond)
        )
        XCTAssertEqual(
            throttle.admit(
                observerKey: observerKey, element: window, nowNanoseconds: start + 120 * Self.millisecond
            ),
            .coalesced
        )
    }

    func testTrailingDeliveryReopensTheWindow() throws {
        let throttle = throttle()
        let window = element(710_003)
        let start: UInt64 = 9_000_000_000
        let key = AXTitleEventThrottle.key(observerKey: observerKey, element: window)

        _ = throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: start)
        _ = throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: start + Self.millisecond)
        _ = try XCTUnwrap(throttle.takePending(key: key, nowNanoseconds: start + Self.interval))

        XCTAssertEqual(
            throttle.admit(
                observerKey: observerKey, element: window, nowNanoseconds: start + Self.interval + 50 * Self.millisecond
            ),
            .armTimer(afterNanoseconds: 200 * Self.millisecond)
        )
    }

    func testALostTimerDoesNotCoalesceNotificationsForever() {
        let throttle = throttle()
        let window = element(710_005)
        let start: UInt64 = 3_000_000_000

        _ = throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: start)
        XCTAssertEqual(
            throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: start + Self.millisecond),
            .armTimer(afterNanoseconds: Self.interval - Self.millisecond)
        )
        // The timer never fires. After the stale limit the next notification arms a fresh one.
        let later = start + AXTitleEventThrottle.staleAfterNanoseconds + Self.millisecond
        XCTAssertEqual(
            throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: later),
            .armTimer(afterNanoseconds: 0)
        )
    }

    func testPruneDropsEntriesWhoseTimerNeverFired() {
        let throttle = throttle()
        let start: UInt64 = 4_000_000_000
        let lost = element(710_006)
        _ = throttle.admit(observerKey: observerKey, element: lost, nowNanoseconds: start)
        _ = throttle.admit(observerKey: observerKey, element: lost, nowNanoseconds: start + Self.millisecond)
        let later = start + AXTitleEventThrottle.staleAfterNanoseconds + Self.millisecond
        for index in 0 ..< AXTitleEventThrottle.pruneThreshold {
            _ = throttle.admit(
                observerKey: observerKey, element: element(pid_t(720_000 + index)), nowNanoseconds: later
            )
        }
        XCTAssertLessThanOrEqual(throttle.trackedElementCount, AXTitleEventThrottle.pruneThreshold)
    }

    func testQuietWindowDeliversTheNextNotificationAtOnce() {
        let throttle = throttle()
        let window = element(710_004)
        let start: UInt64 = 2_000_000_000

        XCTAssertEqual(throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: start), .deliverNow)
        XCTAssertEqual(
            throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: start + Self.interval),
            .deliverNow
        )
    }

    func testDifferentElementsAndObserversThrottleIndependently() {
        let throttle = throttle()
        let now: UInt64 = 3_000_000_000
        let first = element(710_005)
        let second = element(710_006)

        XCTAssertEqual(throttle.admit(observerKey: observerKey, element: first, nowNanoseconds: now), .deliverNow)
        XCTAssertEqual(throttle.admit(observerKey: observerKey, element: second, nowNanoseconds: now), .deliverNow)
        XCTAssertEqual(throttle.admit(observerKey: observerKey + 1, element: first, nowNanoseconds: now), .deliverNow)
        XCTAssertEqual(throttle.trackedElementCount, 3)
    }

    func testRemovingAnObserverDropsItsEntriesOnly() {
        let throttle = throttle()
        let now: UInt64 = 4_000_000_000
        let window = element(710_007)

        _ = throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: now)
        _ = throttle.admit(observerKey: observerKey + 1, element: window, nowNanoseconds: now)
        throttle.removeAll(observerKey: observerKey)

        XCTAssertEqual(throttle.trackedElementCount, 1)
        XCTAssertEqual(throttle.admit(observerKey: observerKey, element: window, nowNanoseconds: now), .deliverNow)
    }

    func testRegistryReturnsTheRegisteredPidWithoutAnAXCall() {
        let registry = AXCallbackGenerationRegistry()
        let generation = registry.currentGeneration

        XCTAssertNil(registry.pid(observerKey: 7))
        XCTAssertTrue(registry.register(
            observerKey: 7, serviceGeneration: generation, callbackGeneration: 1, pid: 710_008
        ))
        XCTAssertTrue(registry.register(observerKey: 8, serviceGeneration: generation, callbackGeneration: 2))
        XCTAssertEqual(registry.pid(observerKey: 7), 710_008)
        XCTAssertNil(registry.pid(observerKey: 8))

        registry.unregister(observerKey: 7)
        XCTAssertNil(registry.pid(observerKey: 7))
    }
}
