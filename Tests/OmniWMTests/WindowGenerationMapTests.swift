// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

final class WindowGenerationMapTests: XCTestCase {
    func testANewerSampleLeavesOlderWritesValidButNotCurrent() {
        let generations = LockedWindowGenerationMap()
        let settled = generations.nextGeneration(for: 1)
        let firstSample = generations.nextSampleGeneration(for: 1)
        let secondSample = generations.nextSampleGeneration(for: 1)

        for generation in [settled, firstSample] {
            XCTAssertTrue(generations.isValid(generation, for: 1))
            XCTAssertFalse(generations.isCurrent(generation, for: 1))
        }
        XCTAssertTrue(generations.isValid(secondSample, for: 1))
        XCTAssertTrue(generations.isCurrent(secondSample, for: 1))
    }

    func testAVerifiedWriteOrCancellationInvalidatesEveryOlderSample() {
        let generations = LockedWindowGenerationMap()
        let first = generations.nextSampleGeneration(for: 1)
        let second = generations.nextSampleGeneration(for: 1)
        let cancellation = generations.nextGeneration(for: 1)
        let revealed = generations.nextSampleGeneration(for: 1)

        XCTAssertFalse(generations.isValid(first, for: 1))
        XCTAssertFalse(generations.isValid(second, for: 1))
        XCTAssertTrue(generations.isValid(cancellation, for: 1))
        XCTAssertTrue(generations.isValid(revealed, for: 1))
    }

    func testRemovalAndRetentionInvalidateOlderSamplesOfAReusedWindowId() {
        let changes: [(LockedWindowGenerationMap) -> Void] = [
            { $0.invalidateAndRemove(1) },
            { $0.retainOnly([2]) }
        ]
        for change in changes {
            let generations = LockedWindowGenerationMap()
            let old = generations.nextSampleGeneration(for: 1)
            change(generations)
            XCTAssertFalse(generations.isValid(old, for: 1))

            let reused = generations.nextSampleGeneration(for: 1)
            XCTAssertFalse(generations.isValid(old, for: 1))
            XCTAssertTrue(generations.isValid(reused, for: 1))
        }
    }

    func testARebindInvalidatesBothWindowIds() {
        let generations = LockedWindowGenerationMap()
        let old = generations.nextSampleGeneration(for: 1)
        let replaced = generations.nextSampleGeneration(for: 2)
        generations.invalidateAndMoveValue(from: 1, to: 2)
        let rebound = generations.nextSampleGeneration(for: 2)

        XCTAssertFalse(generations.isValid(old, for: 1))
        XCTAssertFalse(generations.isValid(old, for: 2))
        XCTAssertFalse(generations.isValid(replaced, for: 2))
        XCTAssertTrue(generations.isValid(rebound, for: 2))
    }

    func testASampleOfOneWindowDoesNotOvertakeAnother() {
        let generations = LockedWindowGenerationMap()
        let first = generations.nextSampleGeneration(for: 1)
        let second = generations.nextSampleGeneration(for: 2)

        XCTAssertTrue(generations.isCurrent(first, for: 1))
        XCTAssertTrue(generations.isCurrent(second, for: 2))
        XCTAssertFalse(generations.isValid(second, for: 1))
    }
}
