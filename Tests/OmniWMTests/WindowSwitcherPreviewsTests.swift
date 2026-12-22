// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

@MainActor
final class WindowSwitcherPreviewsTests: XCTestCase {
    func testReadinessRequiresFreshPreviewsAndResetsBetweenOpenings() throws {
        let first = WindowHandle(id: WindowToken(pid: 1, windowId: 1))
        let second = WindowHandle(id: WindowToken(pid: 1, windowId: 2))
        let cached = try makeOverviewPreviewFrame()
        let fresh = try makeOverviewPreviewFrame(width: 160, height: 120)
        var previews = WindowSwitcherPreviews()

        XCTAssertTrue(previews.isReady(for: []))
        XCTAssertFalse(previews.isReady(for: [first, second]))
        XCTAssertTrue(previews.preview(for: first, candidate: cached, isFresh: false) === cached)
        XCTAssertFalse(previews.isReady(for: [first]))
        XCTAssertTrue(previews.preview(for: first, candidate: fresh, isFresh: true) === fresh)
        XCTAssertTrue(previews.isReady(for: [first]))
        XCTAssertFalse(previews.isReady(for: [first, second]))
        _ = previews.preview(for: second, candidate: nil, isFresh: true)
        XCTAssertFalse(previews.isReady(for: [first, second]))
        XCTAssertTrue(previews.preview(for: second, candidate: fresh, isFresh: true) === fresh)
        XCTAssertTrue(previews.isReady(for: [first, second]))
        previews.removeAll()
        XCTAssertFalse(previews.isReady(for: [first, second]))
    }

    func testFreshFrameReplacesProvisionalCachedPreviewAndResistsStaleReSeeding() throws {
        let handle = WindowHandle(id: WindowToken(pid: 1, windowId: 1))
        let cached = try makeOverviewPreviewFrame()
        let refreshed = try makeOverviewPreviewFrame(width: 160, height: 60)
        let newer = try makeOverviewPreviewFrame(width: 200, height: 150)
        var previews = WindowSwitcherPreviews()

        XCTAssertTrue(previews.preview(for: handle, candidate: cached, isFresh: false) === cached)
        XCTAssertFalse(previews.isReady(for: [handle]))
        XCTAssertTrue(previews.preview(for: handle, candidate: refreshed, isFresh: true) === refreshed)
        XCTAssertTrue(previews.isReady(for: [handle]))
        XCTAssertTrue(previews.preview(for: handle, candidate: cached, isFresh: false) === refreshed)
        XCTAssertTrue(previews.preview(for: handle, candidate: nil, isFresh: false) === refreshed)
        XCTAssertTrue(previews.preview(for: handle, candidate: newer, isFresh: true) === newer)
        XCTAssertNil(previews.preview(for: handle, candidate: nil, isFresh: true))
        XCTAssertFalse(previews.isReady(for: [handle]))
        previews.removeAll()
        XCTAssertFalse(previews.isReady(for: [handle]))
        XCTAssertTrue(previews.preview(for: handle, candidate: refreshed, isFresh: true) === refreshed)
    }

    func testMissingPreviewCanArriveWithoutReplacingOtherWindows() throws {
        let first = WindowHandle(id: WindowToken(pid: 1, windowId: 1))
        let second = WindowHandle(id: WindowToken(pid: 1, windowId: 2))
        let cached = try makeOverviewPreviewFrame()
        let arrived = try makeOverviewPreviewFrame()
        var previews = WindowSwitcherPreviews()

        XCTAssertTrue(previews.preview(for: first, candidate: cached, isFresh: false) === cached)
        XCTAssertNil(previews.preview(for: second, candidate: nil, isFresh: false))
        XCTAssertTrue(previews.preview(for: second, candidate: arrived, isFresh: true) === arrived)
        XCTAssertTrue(previews.preview(for: first, candidate: cached, isFresh: false) === cached)
        XCTAssertTrue(previews.preview(for: first, candidate: arrived, isFresh: true) === arrived)
    }
}
