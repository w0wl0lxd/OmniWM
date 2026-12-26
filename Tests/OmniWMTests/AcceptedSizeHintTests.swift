// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class AcceptedSizeHintTests: XCTestCase {
    private let windowId = 41
    private let frame = CGRect(x: 10, y: 20, width: 300, height: 200)

    func testAnAcceptedSizeIsNotAVerifiedSize() {
        var history = AXAppliedFrameHistory()
        history.noteAcceptedSize(frame.size, for: windowId)

        XCTAssertEqual(history.acceptedSize(for: windowId), frame.size)
        XCTAssertNil(history[windowId]?.verifiedSize)
    }

    func testAnAcceptedSizeIsForgottenWithTheAppliedFrame() {
        var removed = AXAppliedFrameHistory()
        removed.noteAcceptedSize(frame.size, for: windowId)
        removed.removeValue(forKey: windowId)
        XCTAssertNil(removed.acceptedSize(for: windowId))

        var cleared = AXAppliedFrameHistory()
        cleared.noteAcceptedSize(frame.size, for: windowId)
        cleared.removeAll(keepingCapacity: true)
        XCTAssertNil(cleared.acceptedSize(for: windowId))

        var adopted = AXAppliedFrameHistory()
        adopted.noteAcceptedSize(frame.size, for: windowId)
        adopted.adopt(frame.insetBy(dx: -20, dy: 0), for: windowId)
        XCTAssertNil(adopted.acceptedSize(for: windowId))
    }

    func testAnExternalResizeForgetsTheAcceptedSize() {
        let resized = CGRect(x: 10, y: 20, width: 480, height: 200)
        var untracked = AXAppliedFrameHistory()
        untracked.noteAcceptedSize(frame.size, for: windowId)
        XCTAssertFalse(untracked.shouldSuppressRelayout(for: windowId, observedFrame: resized))
        XCTAssertNil(untracked.acceptedSize(for: windowId))

        var tracked = AXAppliedFrameHistory()
        tracked[windowId] = AXAppliedFrameState(frame: frame, verifiedComponents: [], target: nil)
        tracked.noteAcceptedSize(frame.size, for: windowId)
        XCTAssertTrue(tracked.shouldSuppressRelayout(for: windowId, observedFrame: frame))
        XCTAssertEqual(tracked.acceptedSize(for: windowId), frame.size)
        XCTAssertFalse(tracked.shouldSuppressRelayout(for: windowId, observedFrame: resized))
        XCTAssertNil(tracked.acceptedSize(for: windowId))
    }

    func testARekeyMovesTheAcceptedSizeAndDropsTheReplacedOne() {
        var moved = AXAppliedFrameHistory()
        moved.noteAcceptedSize(frame.size, for: windowId)
        moved.rekey(from: windowId, to: 42)
        XCTAssertNil(moved.acceptedSize(for: windowId))
        XCTAssertEqual(moved.acceptedSize(for: 42), frame.size)

        var replaced = AXAppliedFrameHistory()
        replaced.noteAcceptedSize(frame.size, for: 42)
        replaced.rekey(from: windowId, to: 42)
        XCTAssertNil(replaced.acceptedSize(for: 42))
    }
}
