// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class WorkspaceSlideTimingTests: XCTestCase {
    func testAFullRecordFormatsEveryDerivedValue() throws {
        let timing = fullSlide()

        XCTAssertEqual(try XCTUnwrap(timing.pressToFlushMs), 12, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(timing.flushToBeginMs), 4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(timing.motionMs), 200, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(timing.overlayTailMs), 50, accuracy: 0.001)
        XCTAssertEqual(
            timing.line,
            "route=keyboard outcome=slide reason=none end=completed serial=7 display=3 chained=0"
                + " pressToPanelMs=8.00 pressToFlushMs=12.00 flushToBeginMs=4.00 pressToCommitMs=13.00"
                + " commitMs=30.00 pressToPlacementMs=90.00 motionMs=200.00 longestGapMs=134.00"
                + " overlayTailMs=50.00 pressToRemovalMs=266.00 capturesInMotion=0"
                + " sourcePictures=2 sourceMissing=0 sourceOldestMs=1500.00"
                + " destinationPictures=1 destinationMissing=1 destinationOldestMs=20000.00"
        )
    }

    func testACancelledSlideHasNoMotionEndAndNoTail() {
        var timing = WorkspaceSlideTiming(route: .swipe, requestedAt: 100)
        timing.outcome = .slide
        timing.flushedAt = 100.010
        timing.beganAt = 100.020
        timing.noteMainThreadTick(at: 100.028)
        timing.panelRemovedAt = 100.060
        timing.ending = .init(reason: "world-invalidated")

        let fields = parsed(of: timing)
        XCTAssertEqual(fields["outcome"], "slide")
        XCTAssertEqual(fields["end"], "world-invalidated")
        XCTAssertEqual(fields["motionMs"], "none")
        XCTAssertEqual(fields["overlayTailMs"], "none")
        XCTAssertEqual(fields["pressToFlushMs"], "10.00")
        XCTAssertEqual(fields["pressToRemovalMs"], "60.00")
        XCTAssertEqual(fields["longestGapMs"], "32.00")
    }

    func testACutNamesItsReasonAndReportsNoMotion() {
        var timing = WorkspaceSlideTiming(route: .command, requestedAt: 100)
        timing.outcome = .cut("no-picture")
        timing.commitStartedAt = 100.002
        timing.commitEndedAt = 100.042
        timing.noteCaptureStarted(at: 100.050)

        let fields = parsed(of: timing)
        XCTAssertEqual(fields["route"], "command")
        XCTAssertEqual(fields["outcome"], "cut")
        XCTAssertEqual(fields["reason"], "no-picture")
        XCTAssertEqual(fields["pressToCommitMs"], "2.00")
        XCTAssertEqual(fields["commitMs"], "40.00")
        for name in ["pressToFlushMs", "flushToBeginMs", "motionMs", "longestGapMs", "capturesInMotion"] {
            XCTAssertEqual(fields[name], "none", name)
        }
    }

    func testAPlaceholderSlideIsNotACut() {
        var timing = WorkspaceSlideTiming(route: .bar, requestedAt: 100)
        timing.outcome = .placeholder
        timing.destinationPictures = .init(ages: [nil, nil])

        let fields = parsed(of: timing)
        XCTAssertEqual(fields["outcome"], "placeholder")
        XCTAssertEqual(fields["reason"], "none")
        XCTAssertEqual(fields["destinationPictures"], "0")
        XCTAssertEqual(fields["destinationMissing"], "2")
        XCTAssertEqual(fields["destinationOldestMs"], "none")
    }

    func testMissingTimestampsPrintNone() {
        let fields = parsed(of: WorkspaceSlideTiming(route: .keyboard, requestedAt: 100))

        for name in intervalNames + [
            "outcome", "reason", "end", "serial", "display", "capturesInMotion",
            "sourcePictures", "sourceMissing", "sourceOldestMs",
            "destinationPictures", "destinationMissing", "destinationOldestMs"
        ] {
            XCTAssertEqual(fields[name], "none", name)
        }
    }

    func testAnUnsetClockIsMissingAndNotAWrongNumber() {
        for unset in [0, -1, -TimeInterval.infinity, .infinity, .nan] {
            var timing = fullSlide()
            timing.beganAt = unset
            timing.noteMainThreadTick(at: 100.100)
            var fields = parsed(of: timing)
            XCTAssertEqual(fields["flushToBeginMs"], "none", "\(unset)")
            XCTAssertEqual(fields["motionMs"], "none", "\(unset)")
            XCTAssertEqual(fields["longestGapMs"], "none", "\(unset)")
            XCTAssertEqual(fields["pressToFlushMs"], "12.00", "\(unset)")

            fields = parsed(of: WorkspaceSlideTiming(route: .keyboard, requestedAt: unset))
            for name in intervalNames {
                XCTAssertEqual(fields[name], "none", "\(name) \(unset)")
            }
        }
    }

    func testAnAnimationThatBeginsBeforeTheFlushKeepsItsSign() {
        var timing = WorkspaceSlideTiming(route: .keyboard, requestedAt: 100)
        timing.beganAt = 100.004
        timing.flushedAt = 100.006

        XCTAssertEqual(parsed(of: timing)["flushToBeginMs"], "-2.00")
    }

    func testTheLongestGapIgnoresTimeOutsideTheMotion() {
        var timing = WorkspaceSlideTiming(route: .keyboard, requestedAt: 100)
        timing.noteMainThreadTick(at: 99)
        timing.beganAt = 100
        timing.noteMainThreadTick(at: 100.010)
        timing.noteMainThreadTick(at: 100.050)
        timing.noteMainThreadTick(at: 100.060)
        timing.noteMainThreadTick(at: 100.500)
        XCTAssertEqual(parsed(of: timing)["longestGapMs"], "440.00")

        timing.motionEndedAt = 100.080
        XCTAssertEqual(parsed(of: timing)["longestGapMs"], "40.00")

        timing.noteMainThreadTick(at: 101)
        XCTAssertEqual(parsed(of: timing)["longestGapMs"], "40.00")
    }

    func testAStallAtTheEndOfTheMotionCountsUpToTheEnd() {
        var timing = WorkspaceSlideTiming(route: .keyboard, requestedAt: 100)
        timing.beganAt = 100
        timing.noteMainThreadTick(at: 100.010)
        timing.motionEndedAt = 100.200

        XCTAssertEqual(parsed(of: timing)["longestGapMs"], "190.00")
    }

    func testARestartedAnimationMeasuresItsOwnGaps() {
        var timing = WorkspaceSlideTiming(route: .swipe, requestedAt: 100)
        timing.beganAt = 100
        timing.noteMainThreadTick(at: 100.300)
        timing.beganAt = 101
        XCTAssertEqual(parsed(of: timing)["longestGapMs"], "none")

        timing.noteMainThreadTick(at: 101.008)
        XCTAssertEqual(parsed(of: timing)["longestGapMs"], "8.00")
    }

    func testOnlyCapturesBetweenTheFlushAndTheMotionEndCount() {
        var timing = WorkspaceSlideTiming(route: .keyboard, requestedAt: 100)
        for start in [100.005, 100.010, 100.150, 100.216, 100.300] {
            timing.noteCaptureStarted(at: start)
        }
        timing.flushedAt = 100.010
        timing.beganAt = 100.016
        XCTAssertEqual(timing.capturesInMotion, 4)

        timing.motionEndedAt = 100.216
        XCTAssertEqual(timing.capturesInMotion, 2)
    }

    func testAnUnknownEndingNeverReachesTheLine() {
        var timing = fullSlide()
        timing.ending = .init(reason: "Quarterly report - Safari")

        XCTAssertEqual(parsed(of: timing)["end"], "other")
        XCTAssertFalse(timing.line.contains("Safari"))
    }

    func testASwitchEmitsItsLineOnce() {
        var lines: [String] = []
        var timing = fullSlide()
        timing.emit { lines.append($0) }
        timing.ending = .invalidated
        timing.emit { lines.append($0) }

        XCTAssertEqual(lines, [fullSlide().line])
    }

    func testTheSystemLogTakesTheOnlyLineOfASwitch() {
        var lines: [String] = []
        var timing = fullSlide()
        XCTAssertFalse(timing.emitted)
        timing.emit()
        XCTAssertTrue(timing.emitted)
        timing.emit { lines.append($0) }

        XCTAssertEqual(lines, [])
        XCTAssertEqual(WorkspaceSlideTiming.category, "workspace-slide")
    }

    private let intervalNames = [
        "pressToPanelMs", "pressToFlushMs", "flushToBeginMs", "pressToCommitMs", "commitMs",
        "pressToPlacementMs", "motionMs", "longestGapMs", "overlayTailMs", "pressToRemovalMs"
    ]

    private func fullSlide() -> WorkspaceSlideTiming {
        var timing = WorkspaceSlideTiming(route: .keyboard, requestedAt: 100)
        timing.outcome = .slide
        timing.serial = 7
        timing.displayId = 3
        timing.sourcePictures = .init(ages: [0.5, 1.5])
        timing.destinationPictures = .init(ages: [20, nil])
        timing.noteCaptureStarted(at: 100.001)
        timing.panelOrderedAt = 100.008
        timing.flushedAt = 100.012
        timing.beganAt = 100.016
        timing.commitStartedAt = 100.013
        timing.commitEndedAt = 100.043
        timing.noteMainThreadTick(at: 100.050)
        timing.placementSubmittedAt = 100.090
        timing.noteMainThreadTick(at: 100.184)
        timing.noteMainThreadTick(at: 100.220)
        timing.motionEndedAt = 100.216
        timing.panelRemovedAt = 100.266
        timing.ending = .completed
        return timing
    }

    private func parsed(of timing: WorkspaceSlideTiming) -> [String: String] {
        Dictionary(timing.line.split(separator: " ").compactMap { field -> (String, String)? in
            let parts = field.split(separator: "=", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }, uniquingKeysWith: { _, last in last })
    }
}
