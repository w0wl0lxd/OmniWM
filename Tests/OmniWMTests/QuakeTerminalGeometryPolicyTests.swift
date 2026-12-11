// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class QuakeTerminalGeometryPolicyTests: XCTestCase {
    private struct ContainmentCase {
        let label: String
        let frame: CGRect
        let screen: CGRect
        let expected: Bool

        init(_ label: String, _ frame: CGRect, _ screen: CGRect, _ expected: Bool) {
            self.label = label
            self.frame = frame
            self.screen = screen
            self.expected = expected
        }
    }

    private struct ChangedFrameCase {
        let label: String
        let target: CGRect
        let expected: CGRect?
    }

    private let staleFrame = CGRect(x: 640, y: 353, width: 1280, height: 705)
    private let builtInFrame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let builtInVisibleFrame = CGRect(x: 0, y: 0, width: 1728, height: 1084)
    private let externalFrame = CGRect(x: 0, y: 0, width: 2560, height: 1440)

    func testCustomFrameContainmentAcrossDisplayBoundaries() {
        let cases: [ContainmentCase] = [
            ContainmentCase("stale built-in full", staleFrame, builtInFrame, false),
            ContainmentCase("stale built-in visible", staleFrame, builtInVisibleFrame, false),
            ContainmentCase("stale original external", staleFrame, externalFrame, true),
            ContainmentCase("screen equality", builtInFrame, builtInFrame, true),
            ContainmentCase(
                "edge touching minimum",
                CGRect(x: 1528, y: 1017, width: 200, height: 100),
                builtInFrame,
                true
            ),
            ContainmentCase("subpoint overhang", CGRect(x: -0.5, y: 0, width: 200, height: 100), builtInFrame, true),
            ContainmentCase("right overhang", CGRect(x: 1529.5, y: 0, width: 200, height: 100), builtInFrame, false),
            ContainmentCase("left overhang", CGRect(x: -1.5, y: 0, width: 200, height: 100), builtInFrame, false),
            ContainmentCase("zero screen", CGRect(x: 0, y: 0, width: 200, height: 100), .zero, false),
            ContainmentCase("non-target display", CGRect(x: 1728, y: 0, width: 200, height: 100), builtInFrame, false)
        ]
        for row in cases {
            XCTAssertEqual(
                QuakeTerminalGeometryPolicy.customFrameFits(row.frame, in: row.screen),
                row.expected,
                row.label
            )
        }
    }

    func testConfiguredFrameSizeFallsBackForNonFiniteOrNonPositiveVisibleFrames() {
        let invalidFrames: [CGRect] = [
            .zero,
            .null,
            CGRect(x: 0, y: 0, width: -500, height: 600),
            CGRect(x: 0, y: 0, width: CGFloat.nan, height: CGFloat.infinity)
        ]
        for frame in invalidFrames {
            let size = QuakeTerminalGeometryPolicy.configuredFrameSize(
                visibleFrame: frame,
                widthPercent: 50,
                heightPercent: 50
            )
            XCTAssertTrue(size.width.isFinite)
            XCTAssertTrue(size.height.isFinite)
            XCTAssertGreaterThanOrEqual(size.width, QuakeTerminalGeometryPolicy.minimumFrameWidthPoints)
            XCTAssertGreaterThanOrEqual(size.height, QuakeTerminalGeometryPolicy.minimumFrameHeightPoints)
        }
    }

    func testChangedFrameReturnsExactOptionalFrame() {
        let moved = staleFrame.offsetBy(dx: 10, dy: -5)
        let resized = CGRect(x: 640, y: 353, width: 1200, height: 700)
        let cases: [ChangedFrameCase] = [
            ChangedFrameCase(label: "identical", target: staleFrame, expected: nil),
            ChangedFrameCase(label: "moved", target: moved, expected: moved),
            ChangedFrameCase(label: "resized", target: resized, expected: resized)
        ]
        for row in cases {
            XCTAssertEqual(
                QuakeTerminalGeometryPolicy.changedFrame(from: staleFrame, to: row.target),
                row.expected,
                row.label
            )
        }
    }
}
