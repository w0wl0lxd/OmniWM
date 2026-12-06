// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

// Carries the window dictionaries across the isolation hop; the test reads them on one thread.
private struct WindowListBox: @unchecked Sendable {
    let value: [[String: Any]]
}

@MainActor
private final class DetectorProbe {
    var calls: [(option: CGWindowListOption, windowId: CGWindowID)] = []
    var windows: [[String: Any]] = []
    var elapsed: Duration = .zero
    let origin = ContinuousClock.now

    func detector() -> ScreenshotSelectionDetector {
        ScreenshotSelectionDetector(
            windowList: { [self] option, windowId in
                let box = MainActor.assumeIsolated {
                    calls.append((option, windowId))
                    return WindowListBox(value: windows)
                }
                return box.value
            },
            isSelectionWindow: { $0["selection"] as? Bool == true },
            now: { [self] in MainActor.assumeIsolated { origin + elapsed } }
        )
    }
}

@MainActor
final class ScreenshotSelectionDetectorTests: XCTestCase {
    func testTenChecksInsideTheCacheLifetimeQueryTheWindowServerOnce() {
        let probe = DetectorProbe()
        var detector = probe.detector()

        for index in 0 ..< 10 {
            probe.elapsed = .milliseconds(index * 9)
            XCTAssertFalse(detector.isActive())
        }

        XCTAssertEqual(probe.calls.count, 1)
    }

    func testCheckAfterTheCacheLifetimeQueriesAgain() {
        let probe = DetectorProbe()
        var detector = probe.detector()

        XCTAssertFalse(detector.isActive())
        probe.elapsed = ScreenshotSelectionDetector.cacheLifetime
        XCTAssertFalse(detector.isActive())

        XCTAssertEqual(probe.calls.count, 2)
    }

    func testSelectionWindowIsFoundAndThenRecheckedByItsOwnId() {
        let probe = DetectorProbe()
        probe.windows = [
            ["selection": false, kCGWindowNumber as String: NSNumber(value: 1)],
            ["selection": true, kCGWindowNumber as String: NSNumber(value: 42)]
        ]
        var detector = probe.detector()

        XCTAssertTrue(detector.isActive())
        XCTAssertEqual(probe.calls.count, 1)
        XCTAssertEqual(probe.calls[0].windowId, kCGNullWindowID)

        probe.elapsed = .seconds(1)
        XCTAssertTrue(detector.isActive())
        XCTAssertEqual(probe.calls.count, 2)
        XCTAssertEqual(probe.calls[1].option, .optionIncludingWindow)
        XCTAssertEqual(probe.calls[1].windowId, 42)
    }

    func testSelectionEndingIsSeenOnceTheCacheExpires() {
        let probe = DetectorProbe()
        probe.windows = [["selection": true, kCGWindowNumber as String: NSNumber(value: 7)]]
        var detector = probe.detector()
        XCTAssertTrue(detector.isActive())

        probe.windows = []
        probe.elapsed = .milliseconds(50)
        XCTAssertTrue(detector.isActive())
        probe.elapsed = .milliseconds(150)
        XCTAssertFalse(detector.isActive())
    }
}
