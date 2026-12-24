// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import IOSurface
@testable import OmniWM
import os
import XCTest

@MainActor
final class OverviewPreviewRetentionTests: XCTestCase {
    func testSelectedRequestStartsFirstAndReprioritizesQueuedSourcesWithoutRestarting() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let handles = handles(count: 7)
        let requests = requests(for: handles)
        capture.reconcile(represented: Set(handles), visible: requests, prioritizing: handles[6])
        try await driver.waitForStarts(4)
        XCTAssertEqual(driver.streams.map(\.request.handle), [handles[6]] + Array(handles.prefix(3)))

        capture.reconcile(represented: Set(handles), visible: requests, prioritizing: handles[5])
        XCTAssertEqual(driver.streams.count, 4)
        XCTAssertTrue(driver.streams.allSatisfy { $0.stopCount == 0 })
        driver.streams[0].completeStart()
        try await driver.waitForStarts(5)
        XCTAssertTrue(driver.streams[4].request.handle === handles[5])
        capture.clear()
        driver.completeAllStarts()
        try await driver.waitForStops(5)
    }

    func testBudgetPreservesLiveAndClosingFramesThenKeepsRecentRequestsInsteadOfLatestVideo() async throws {
        let frames = try (0 ..< 3).map { _ in try makeOverviewPreviewFrame() }
        let budget = frames[0].surface.allocationSize + frames[1].surface.allocationSize
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(maximumRetainedBytes: budget)
        defer {
            capture.clear()
            driver.finish()
        }
        let handles = handles(count: 3)
        let requests = requests(for: handles)
        capture.reconcile(represented: Set(handles), visible: requests)
        try await driver.waitForStarts(3)
        driver.completeAllStarts()
        for index in frames.indices {
            try await publish(frames[index], through: driver.streams[index], into: capture)
        }
        XCTAssertGreaterThan(capture.cachedByteCount, budget)
        capture.releaseCache()
        XCTAssertGreaterThan(capture.cachedByteCount, budget)

        capture.reconcile(represented: Set(handles), visible: requests, prioritizing: handles[1])
        try await publish(frames[2], through: driver.streams[2], into: capture)
        capture.reconcile(represented: Set(handles), visible: [])
        XCTAssertGreaterThan(capture.cachedByteCount, budget)
        driver.makeCapture(consumer: .workspaceBarHover, maximumRetainedBytes: budget).clear()
        XCTAssertGreaterThan(capture.cachedByteCount, budget)
        driver.coordinator.releaseCaches(reason: .memoryPressure)
        XCTAssertGreaterThan(capture.cachedByteCount, budget)
        var removed: [WindowHandle] = []
        capture.onPreview = { handle, frame in if frame == nil { removed.append(handle) } }
        capture.clear()
        try await driver.waitForStops(3)

        XCTAssertEqual(capture.cachedByteCount, budget)
        XCTAssertTrue(capture.preview(for: handles[0]) === frames[0])
        XCTAssertTrue(capture.preview(for: handles[1]) === frames[1])
        XCTAssertNil(capture.preview(for: handles[2]))
        XCTAssertEqual(removed, [handles[2]])
        driver.streams[2].output.offer(frames[2])
        XCTAssertNil(driver.streams[2].output.take())
        XCTAssertNil(capture.preview(for: handles[2]))
        capture.releaseCache()
        XCTAssertEqual(capture.cachedByteCount, 0)
    }

    func testBudgetUsesReplacementAllocationAndSkipsOversizedRecentFrame() async throws {
        let small = try makeOverviewPreviewFrame()
        let replacement = try makeOverviewPreviewFrame(width: 160, height: 120)
        let oversized = try makeOverviewPreviewFrame(width: 1024, height: 1024)
        let budget = replacement.surface.allocationSize + small.surface.allocationSize
        XCTAssertGreaterThan(oversized.surface.allocationSize, budget)
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(maximumRetainedBytes: budget)
        defer {
            capture.clear()
            driver.finish()
        }
        let handles = handles(count: 3)
        let requests = requests(for: handles)
        capture.reconcile(represented: Set(handles), visible: requests)
        try await driver.waitForStarts(3)
        driver.completeAllStarts()
        try await publish(small, through: driver.streams[0], into: capture)
        try await publish(oversized, through: driver.streams[1], into: capture)
        try await publish(small, through: driver.streams[2], into: capture)
        try await publish(replacement, through: driver.streams[0], into: capture)
        XCTAssertEqual(capture.cachedByteCount, budget + oversized.surface.allocationSize)
        capture.reconcile(represented: Set(handles), visible: requests, prioritizing: handles[1])
        capture.clear()
        try await driver.waitForStops(3)

        XCTAssertEqual(capture.cachedByteCount, budget)
        XCTAssertTrue(capture.preview(for: handles[0]) === replacement)
        XCTAssertNil(capture.preview(for: handles[1]))
        XCTAssertTrue(capture.preview(for: handles[2]) === small)
        capture.reconcile(represented: Set(handles), visible: [requests[0]])
        XCTAssertTrue(capture.preview(for: handles[0]) === replacement)
        try await driver.waitForStarts(4)
        capture.clear()
        driver.completeAllStarts()
        try await driver.waitForStops(4)
    }

    func testCacheHitRecencySurvivesLaterLiveFramePublication() async throws {
        let frames = try (0 ..< 3).map { _ in try makeOverviewPreviewFrame() }
        let driver = OverviewPreviewTestDriver()
        let budget = frames[0].surface.allocationSize * 2
        let capture = driver.makeCapture(maximumRetainedBytes: budget)
        defer {
            capture.clear()
            driver.finish()
        }
        let handles = handles(count: 3)
        capture.reconcile(
            represented: Set(handles), visible: requests(for: handles), prioritizing: handles[1]
        )
        try await driver.waitForStarts(3)
        driver.completeAllStarts()
        for stream in driver.streams {
            let index = try XCTUnwrap(handles.firstIndex(of: stream.request.handle))
            try await publish(frames[index], through: stream, into: capture)
        }
        XCTAssertTrue(capture.preview(for: handles[2]) === frames[2])
        let replacement = try makeOverviewPreviewFrame()
        let stream = try XCTUnwrap(driver.streams.first { $0.request.handle === handles[2] })
        try await publish(replacement, through: stream, into: capture)
        capture.clear()
        try await driver.waitForStops(3)
        XCTAssertEqual(capture.cachedByteCount, budget)
        XCTAssertNil(capture.preview(for: handles[0]))
        XCTAssertTrue(capture.preview(for: handles[1]) === frames[1])
        XCTAssertTrue(capture.preview(for: handles[2]) === replacement)
        capture.releaseCache()
    }

    func testExpiredCachedPreviewIsEvictedInsteadOfFlashingOnReopen() async throws {
        let currentTime = OSAllocatedUnfairLock<CFTimeInterval>(initialState: 100)
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(
            maximumRetainedPreviewAge: 15,
            now: { currentTime.withLock { $0 } }
        )
        defer {
            capture.clear()
            driver.finish()
        }
        let window = handles(count: 1)[0]
        let staleFrame = try makeOverviewPreviewFrame()
        capture.reconcile(represented: [window], visible: requests(for: [window]))
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(staleFrame, through: driver.streams[0], into: capture)
        capture.clear()
        try await driver.waitForStops(1)

        currentTime.withLock { $0 = 110 }
        XCTAssertTrue(capture.preview(for: window) === staleFrame)

        currentTime.withLock { $0 = 116 }
        XCTAssertNil(capture.preview(for: window))
        XCTAssertEqual(capture.cachedByteCount, 0)
    }

    func testExpiredCachedPreviewIsEvictedOnReconcileOpenAndNotSharedAcrossConsumers() async throws {
        let currentTime = OSAllocatedUnfairLock<CFTimeInterval>(initialState: 200)
        let driver = OverviewPreviewTestDriver()
        let owner = driver.makeCapture(
            consumer: .overview,
            maximumRetainedPreviewAge: 10,
            now: { currentTime.withLock { $0 } }
        )
        let adopter = driver.makeCapture(
            consumer: .workspaceBarHover,
            maximumRetainedPreviewAge: 10,
            now: { currentTime.withLock { $0 } }
        )
        defer {
            owner.clear()
            adopter.clear()
            driver.finish()
        }
        let window = handles(count: 1)[0]
        let staleFrame = try makeOverviewPreviewFrame()
        owner.reconcile(represented: [window], visible: requests(for: [window]))
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(staleFrame, through: driver.streams[0], into: owner)
        owner.clear()
        try await driver.waitForStops(1)

        currentTime.withLock { $0 = 215 }
        XCTAssertNil(adopter.preview(for: window))

        var cleared: [WindowHandle] = []
        owner.onPreview = { handle, frame in if frame == nil { cleared.append(handle) } }
        owner.reconcile(represented: [window], visible: requests(for: [window]))
        XCTAssertEqual(cleared, [window])
        XCTAssertNil(owner.preview(for: window))
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        owner.clear()
        try await driver.waitForStops(2)
    }

    func testTrimRetainedPreviewsEvictsExpiredPreviewBeforeFreshPreviewUnderBudget() async throws {
        let currentTime = OSAllocatedUnfairLock<CFTimeInterval>(initialState: 300)
        let staleFrame = try makeOverviewPreviewFrame()
        let freshFrame = try makeOverviewPreviewFrame()
        let budget = freshFrame.surface.allocationSize
        let driver = OverviewPreviewTestDriver()
        let first = driver.makeCapture(
            consumer: .overview,
            maximumRetainedBytes: budget,
            maximumRetainedPreviewAge: 10,
            now: { currentTime.withLock { $0 } }
        )
        let second = driver.makeCapture(
            consumer: .windowSwitcher,
            adoptsProvisionalPreviews: false,
            maximumRetainedBytes: budget,
            maximumRetainedPreviewAge: 10,
            now: { currentTime.withLock { $0 } }
        )
        defer {
            first.clear()
            second.clear()
            driver.finish()
        }
        let windows = handles(count: 2)
        first.reconcile(represented: [windows[0]], visible: requests(for: [windows[0]]))
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(staleFrame, through: driver.streams[0], into: first)
        first.clear()
        try await driver.waitForStops(1)

        currentTime.withLock { $0 = 308 }
        second.reconcile(represented: [windows[1]], visible: requests(for: [windows[1]]))
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        try await publish(freshFrame, through: driver.streams[1], into: second)
        currentTime.withLock { $0 = 309 }
        XCTAssertTrue(first.preview(for: windows[0]) === staleFrame)

        currentTime.withLock { $0 = 312 }
        second.clear()
        try await driver.waitForStops(2)

        XCTAssertEqual(first.cachedByteCount, 0)
        XCTAssertNil(first.preview(for: windows[0]))
        XCTAssertTrue(second.preview(for: windows[1]) === freshFrame)
    }

    func testWarmedSwipePreviewOutlivesRetentionAgeWithoutReachingOtherConsumers() async throws {
        let currentTime = OSAllocatedUnfairLock<CFTimeInterval>(initialState: 400)
        let driver = OverviewPreviewTestDriver()
        let swipe = driver.makeCapture(
            consumer: .workspaceSwipe,
            adoptsProvisionalPreviews: false,
            maximumRetainedPreviewAge: 10,
            now: { currentTime.withLock { $0 } }
        )
        let overview = driver.makeCapture(
            maximumRetainedPreviewAge: 10,
            now: { currentTime.withLock { $0 } }
        )
        defer {
            swipe.clear()
            overview.clear()
            driver.finish()
        }
        let window = handles(count: 1)[0]
        let request = requests(for: [window])[0]
        let warmed = try makeOverviewPreviewFrame()
        swipe.reconcile(
            represented: [window],
            visible: [request],
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: true
        )
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(warmed, through: driver.streams[0], into: swipe)
        try await driver.waitForStops(1)
        swipe.clear()

        currentTime.withLock { $0 = 500 }
        driver.coordinator.trimRetainedPreviews()

        XCTAssertTrue(swipe.preview(satisfying: request) === warmed)
        XCTAssertNil(overview.preview(for: window))
    }

    private func handles(count: Int) -> [WindowHandle] {
        (1 ... count).map { WindowHandle(id: WindowToken(pid: 123, windowId: $0)) }
    }

    private func requests(for handles: [WindowHandle]) -> [OverviewPreviewRequest] {
        handles.map { OverviewPreviewRequest(handle: $0, pixelWidth: 80, pixelHeight: 60) }
    }

    private func publish(
        _ frame: OverviewPreviewFrame,
        through stream: OverviewPreviewTestStream,
        into capture: OverviewThumbnailCapture
    ) async throws {
        let published = expectation(description: "requested preview published")
        capture.onPreview = { handle, preview in
            if handle === stream.request.handle, preview === frame { published.fulfill() }
        }
        stream.output.offer(frame)
        guard await XCTWaiter.fulfillment(of: [published], timeout: failureBound) == .completed else {
            XCTFail("Expected preview publication")
            throw OverviewPreviewTestWaitError.publication
        }
    }
}
