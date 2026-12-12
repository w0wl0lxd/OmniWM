// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

final class BoundedAXReadTests: XCTestCase {
    private final class Journal: @unchecked Sendable {
        var events: [String] = []
        var timeouts: [Float] = []
    }

    private func environment(
        journal: Journal,
        setResult: AXError = .success,
        readResult: AXError,
        readValue: CFTypeRef? = nil
    ) -> BoundedAXReadEnvironment {
        BoundedAXReadEnvironment(
            setTimeout: { _, timeout in
                journal.events.append("set")
                journal.timeouts.append(timeout)
                return setResult
            },
            copyAttribute: { _, _ in
                journal.events.append("read")
                return (readResult, readValue)
            }
        )
    }

    func testTimeoutIsSetBeforeTheReadAndResetAfterwards() {
        let journal = Journal()
        let element = AXUIElementCreateApplication(91_700)
        let readTimeout: Float = 0.25

        let value = BoundedAXRead.copyAttribute(
            kAXFocusedWindowAttribute as CFString,
            of: element,
            timeout: readTimeout,
            environment: environment(journal: journal, readResult: .success, readValue: "focused" as CFString)
        )

        XCTAssertEqual(value as? String, "focused")
        XCTAssertEqual(journal.events, ["set", "read", "set"])
        XCTAssertEqual(journal.timeouts, [readTimeout, 0])
    }

    func testCannotCompleteReturnsNilAndStillResetsTheTimeout() {
        let journal = Journal()
        let element = AXUIElementCreateApplication(91_701)

        let value = BoundedAXRead.copyAttribute(
            kAXFocusedWindowAttribute as CFString,
            of: element,
            environment: environment(journal: journal, readResult: .cannotComplete)
        )

        XCTAssertNil(value)
        XCTAssertEqual(journal.events, ["set", "read", "set"])
        XCTAssertEqual(journal.timeouts, [BoundedAXRead.defaultTimeout, 0])
    }

    func testFailedTimeoutSetStillReadsAndResets() {
        let journal = Journal()
        let element = AXUIElementCreateApplication(91_702)

        let value = BoundedAXRead.copyAttribute(
            kAXFocusedWindowAttribute as CFString,
            of: element,
            environment: environment(
                journal: journal,
                setResult: .invalidUIElement,
                readResult: .success,
                readValue: "kept" as CFString
            )
        )

        XCTAssertEqual(value as? String, "kept")
        XCTAssertEqual(journal.events, ["set", "read", "set"])
    }

    func testTimeoutIsCountedAsAFallbackFiring() {
        let before = FallbackFiringRecorder.shared.count(.ax, "boundedReadTimeout")
        _ = BoundedAXRead.copyAttribute(
            kAXFocusedWindowAttribute as CFString,
            of: AXUIElementCreateApplication(91_703),
            environment: environment(journal: Journal(), readResult: .cannotComplete)
        )

        XCTAssertEqual(FallbackFiringRecorder.shared.count(.ax, "boundedReadTimeout"), before + 1)
    }

    func testNonTimeoutFailureReturnsNilWithoutCountingATimeout() {
        let journal = Journal()
        let before = FallbackFiringRecorder.shared.count(.ax, "boundedReadTimeout")

        let value = BoundedAXRead.copyAttribute(
            kAXFocusedWindowAttribute as CFString,
            of: AXUIElementCreateApplication(91_704),
            environment: environment(journal: journal, readResult: .noValue)
        )

        XCTAssertNil(value)
        XCTAssertEqual(journal.events, ["set", "read", "set"])
        XCTAssertEqual(FallbackFiringRecorder.shared.count(.ax, "boundedReadTimeout"), before)
    }
}
