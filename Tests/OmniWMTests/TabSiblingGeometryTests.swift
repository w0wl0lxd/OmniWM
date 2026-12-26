// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class TabSiblingGeometryTests: XCTestCase {
    private let closed = CGRect(x: 8, y: 40, width: 1264, height: 1040)

    func testOffscreenHelperWindowsAreNotTabSiblings() {
        let helpers = [
            CGRect(x: 0, y: 617, width: 500, height: 500),
            CGRect(x: 0, y: 617, width: 960, height: 720),
            CGRect(x: 0, y: 0, width: 1728, height: 33),
            CGRect(x: 8, y: 40, width: 84, height: 77)
        ]
        for helper in helpers {
            XCTAssertFalse(AXEventHandler.mayBeTabSibling(helper, ofClosed: [closed]), "\(helper)")
        }
    }

    func testATabKeepsTheHoldWhenItsFrameIsCurrentOrOlderThanTheLastChange() {
        let siblings = [
            closed,
            closed.offsetBy(dx: -1280, dy: 0),
            closed.offsetBy(dx: 700, dy: 500),
            CGRect(x: 8, y: 40, width: 600, height: 500),
            CGRect(x: -900, y: 40, width: 800, height: 1040),
            CGRect(x: 8, y: 600, width: 1264, height: 480)
        ]
        for sibling in siblings {
            XCTAssertTrue(AXEventHandler.mayBeTabSibling(sibling, ofClosed: [closed]), "\(sibling)")
        }
    }

    func testATabWithAFrameFromAnotherDisplayIsNotFound() {
        let closedAfterMove = CGRect(x: -88, y: -1047, width: 944, height: 1039)
        let hiddenTab = CGRect(x: 872, y: 41, width: 848, height: 1068)
        XCTAssertFalse(AXEventHandler.mayBeTabSibling(hiddenTab, ofClosed: [closedAfterMove]))
    }

    func testAnUnknownClosedFrameKeepsTheHoldForAnyLargeWindow() {
        let helper = CGRect(x: 0, y: 617, width: 500, height: 500)
        XCTAssertTrue(AXEventHandler.mayBeTabSibling(helper, ofClosed: [nil]))
        XCTAssertTrue(AXEventHandler.mayBeTabSibling(helper, ofClosed: [closed, nil]))
        XCTAssertFalse(AXEventHandler.mayBeTabSibling(CGRect(x: 0, y: 0, width: 500, height: 33), ofClosed: [nil]))
    }

    func testAWindowIsComparedWithEveryCloseInTheBurst() {
        let second = CGRect(x: 0, y: 600, width: 520, height: 480)
        let helper = CGRect(x: 0, y: 617, width: 500, height: 500)
        XCTAssertTrue(AXEventHandler.mayBeTabSibling(helper, ofClosed: [closed, second]))
    }
}
