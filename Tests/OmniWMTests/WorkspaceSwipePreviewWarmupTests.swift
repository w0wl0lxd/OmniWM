// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceSwipePreviewWarmupTests: XCTestCase {
    func testWarmupStopsEachStreamAtFirstFrameAndCompletesWithoutPanel() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let first = item(1)
        let second = item(2)
        preview.warm(source: [first], destination: [second], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        XCTAssertTrue(preview.isWarming)
        XCTAssertTrue(capture.hasPendingFirstFrames)

        try await publish(try makeOverviewPreviewFrame(), through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)
        XCTAssertTrue(preview.isWarming)
        XCTAssertTrue(capture.hasPendingFirstFrames)
        XCTAssertEqual(driver.streams[0].stopCount, 1)
        XCTAssertEqual(driver.streams[1].stopCount, 0)
        try await publish(try makeOverviewPreviewFrame(), through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)

        XCTAssertFalse(preview.isWarming)
        XCTAssertFalse(capture.hasPendingFirstFrames)
        XCTAssertFalse(preview.isVisible)
        XCTAssertNotNil(capture.preview(for: first.handle))
        XCTAssertNotNil(capture.preview(for: second.handle))
        driver.streams[0].output.offer(try makeOverviewPreviewFrame())
        XCTAssertNil(driver.streams[0].output.take())
        XCTAssertEqual(driver.streams.count, 2)
    }

    func testWarmupCompletesWhenOneRequestFailsAndOtherPublishes() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let first = item(1)
        let second = item(2)
        preview.warm(source: [first], destination: [second], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.streams[0].completeStart(error: NSError(domain: "Warmup test", code: 1))
        driver.streams[1].completeStart()
        try await driver.waitForStops(1)
        XCTAssertTrue(preview.isWarming)

        try await publish(try makeOverviewPreviewFrame(), through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)

        XCTAssertFalse(preview.isWarming)
        XCTAssertFalse(capture.hasPendingFirstFrames)
        XCTAssertNil(capture.preview(for: first.handle))
        XCTAssertNotNil(capture.preview(for: second.handle))
        XCTAssertFalse(preview.isVisible)
    }

    func testPreparationConvertsWarmupToContinuousCapture() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let item = item(1)
        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        preview.prepare(source: [item], destination: [], monitor: monitor)
        XCTAssertFalse(preview.isWarming)

        try await publish(try makeOverviewPreviewFrame(), through: driver.streams[0], into: capture)
        XCTAssertEqual(driver.streams[0].stopCount, 0)
        let second = try makeOverviewPreviewFrame()
        try await publish(second, through: driver.streams[0], into: capture)
        XCTAssertTrue(capture.preview(for: item.handle) === second)
        XCTAssertEqual(driver.streams.count, 1)
        preview.stop()
        try await driver.waitForStops(1)
    }

    func testCandidateChangesRetainImagesAndRekeyInvalidatesUnrepresentedCache() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let first = item(1)
        let second = item(2)
        let firstFrame = try makeOverviewPreviewFrame()
        preview.warm(source: [first], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(firstFrame, through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)

        preview.warm(source: [second], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        XCTAssertTrue(capture.preview(for: first.handle) === firstFrame)
        driver.completeAllStarts()
        try await publish(try makeOverviewPreviewFrame(), through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)
        XCTAssertTrue(capture.preview(for: first.handle) === firstFrame)

        first.handle.id = WindowToken(pid: 123, windowId: 3)
        XCTAssertNil(capture.preview(for: first.handle))
        preview.prepare(source: [first], destination: [], monitor: monitor)
        try await driver.waitForStarts(3)
        XCTAssertNil(capture.preview(for: first.handle))
        XCTAssertNotNil(capture.preview(for: second.handle))
        driver.completeAllStarts()
        preview.stop()
        try await driver.waitForStops(3)
    }

    func testLateRetiredSourceCannotCompleteReplacementWarmup() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let original = item(1)
        let replacement = item(1)
        preview.warm(source: [original], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        preview.warm(source: [replacement], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        try await driver.waitForStops(1)
        driver.streams[0].output.offer(try makeOverviewPreviewFrame())
        XCTAssertNil(driver.streams[0].output.take())
        XCTAssertTrue(preview.isWarming)
        XCTAssertNil(capture.preview(for: replacement.handle))

        try await publish(try makeOverviewPreviewFrame(), through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)
        XCTAssertFalse(preview.isWarming)
        XCTAssertNotNil(capture.preview(for: replacement.handle))
        XCTAssertNil(capture.preview(for: original.handle))
    }

    func testRetainedCandidateImagesStillRespectBudgetAfterWarmup() async throws {
        let frame = try makeOverviewPreviewFrame()
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(maximumRetainedBytes: frame.surface.allocationSize)
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let first = item(1)
        let second = item(2)
        preview.warm(source: [first], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(frame, through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)
        preview.warm(source: [second], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        let recent = try makeOverviewPreviewFrame()
        try await publish(recent, through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)

        XCTAssertFalse(preview.isWarming)
        XCTAssertEqual(capture.cachedByteCount, recent.surface.allocationSize)
        XCTAssertTrue(capture.preview(for: second.handle) === recent)
        XCTAssertNil(capture.preview(for: first.handle))
        capture.releaseCache()
        XCTAssertEqual(capture.cachedByteCount, 0)
    }

    func testCaptureRequestUsesNativeScaleOnlyWhileTheItemSetFitsTheByteBudget() {
        let item = WorkspaceSwipePreview.Item(
            handle: WindowHandle(id: WindowToken(pid: 123, windowId: 1)),
            frame: CGRect(x: 0, y: 0, width: 1000, height: 600)
        )
        let native = item.captureRequest(backingScale: 2)
        XCTAssertEqual(native.pixelWidth, 2000)
        XCTAssertEqual(native.pixelHeight, 1200)
        let point = item.captureRequest(backingScale: 1)
        XCTAssertEqual(point.pixelWidth, 1000)
        XCTAssertEqual(point.pixelHeight, 600)

        let nativeBytes = 2000 * 1200 * 4
        let under = WorkspaceSwipePreview.captureScale(for: [item], backingScale: 2, byteBudget: nativeBytes)
        let over = WorkspaceSwipePreview.captureScale(for: [item], backingScale: 2, byteBudget: nativeBytes - 1)
        XCTAssertEqual(under, 2)
        XCTAssertEqual(over, 1)
        XCTAssertEqual(item.captureRequest(backingScale: under).pixelWidth, 2000)
        XCTAssertEqual(item.captureRequest(backingScale: under).pixelHeight, 1200)
        XCTAssertEqual(item.captureRequest(backingScale: over).pixelWidth, 1000)
        XCTAssertEqual(item.captureRequest(backingScale: over).pixelHeight, 600)
        XCTAssertEqual(WorkspaceSwipePreview.captureScale(for: [item], backingScale: 1, byteBudget: .max), 1)
    }

    func testWarmCapturesAtNativeScaleWhileTheSetFitsHalfTheCacheBudget() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(maximumRetainedBytes: 64 * 1_024 * 1_024)
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture, backingScale: 2)
        defer { preview.stop() }
        let item = item(1)
        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        XCTAssertEqual(driver.streams[0].request.pixelWidth, 800)
        XCTAssertEqual(driver.streams[0].request.pixelHeight, 600)
        driver.completeAllStarts()
        preview.stop()
        try await driver.waitForStops(1)
    }

    func testSevenRetinaCandidatesRemainCachedAfterWarmupThroughTheOneXFallback() async throws {
        let budget = 128 * 1_024 * 1_024
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(maximumRetainedBytes: budget)
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture, backingScale: 2)
        defer { preview.stop() }
        let items = (0 ..< 7).map { index in
            WorkspaceSwipePreview.Item(
                handle: WindowHandle(id: WindowToken(pid: 123, windowId: 100 + index)),
                frame: CGRect(
                    x: 0, y: 0,
                    width: index == 6 ? 2554 : 1259,
                    height: index == 6 ? 1404 : 1380
                )
            )
        }
        let nativeBytes = items.reduce(0) { total, item in
            let request = item.captureRequest(backingScale: 2)
            return total + request.pixelWidth * request.pixelHeight * 4
        }
        XCTAssertGreaterThan(
            nativeBytes,
            budget / 2,
            "The native set must exceed the byte budget to exercise the fallback"
        )

        preview.warm(source: Array(items[0 ..< 3]), destination: Array(items[3...]), monitor: monitor)
        try await driver.waitForStarts(4)
        XCTAssertEqual(driver.streams.count, 4)
        driver.completeAllStarts()
        try await driver.waitForStarts(7)
        driver.completeAllStarts()
        for stream in driver.streams {
            let item = try XCTUnwrap(items.first { $0.handle == stream.request.handle })
            XCTAssertEqual(stream.request.pixelWidth, Int(item.frame.width), "Fallback must request 1x pixels")
            XCTAssertEqual(stream.request.pixelHeight, Int(item.frame.height))
            let frame = try makeOverviewPreviewFrame(
                width: stream.request.pixelWidth,
                height: stream.request.pixelHeight
            )
            try await publish(frame, through: stream, into: capture)
        }
        try await driver.waitForStops(7)
        XCTAssertFalse(capture.hasPendingFirstFrames)
        XCTAssertFalse(preview.isWarming)

        XCTAssertLessThanOrEqual(capture.cachedByteCount, budget)
        for item in items {
            XCTAssertNotNil(
                capture.preview(for: item.handle),
                "Warmup evicted current candidate \(item.handle.token.windowId) before the gesture could use it"
            )
        }
        XCTAssertTrue(driver.streams.allSatisfy { $0.stopCount == 1 })
    }

    func testBackingScaleChangeReRequestsCachedPreviewsAtTheNewScale() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let scale = WarmupTestValue<CGFloat>(1)
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(), previewCapture: capture, hasCaptureAccess: { true },
            backingScale: { _ in scale.value }
        )
        defer { preview.stop() }
        let item = item(1)
        let first = try makeOverviewPreviewFrame()
        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        XCTAssertEqual(driver.streams[0].request.pixelWidth, 400)
        driver.completeAllStarts()
        try await publish(first, through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)

        preview.warm(source: [item], destination: [], monitor: monitor)
        XCTAssertEqual(driver.streams.count, 1, "An unchanged scale must reuse the cached preview")

        scale.value = 2
        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        XCTAssertEqual(driver.streams[1].request.pixelWidth, 800)
        XCTAssertEqual(driver.streams[1].request.pixelHeight, 600)
        XCTAssertTrue(capture.preview(for: item.handle) === first, "The old preview serves until the sharper one lands")
        driver.completeAllStarts()
        let sharp = try makeOverviewPreviewFrame(width: 800, height: 600)
        try await publish(sharp, through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)
        XCTAssertTrue(capture.preview(for: item.handle) === sharp)
    }

    func testWarmRefreshesACachedPreviewOnceItIsOlderThanTheRefreshInterval() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let now = WarmupTestValue<CFTimeInterval>(100)
        capture.currentTime = { now.value }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let item = item(1)
        let stale = try makeOverviewPreviewFrame()
        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(stale, through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)

        now.value += WorkspaceSwipePreview.previewRefreshInterval - 1
        preview.warm(source: [item], destination: [], monitor: monitor)
        XCTAssertEqual(driver.streams.count, 1, "A fresh cached preview must not be captured again")

        now.value += 2
        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        XCTAssertTrue(capture.preview(for: item.handle) === stale, "The stale preview serves until the refresh lands")
        driver.completeAllStarts()
        let fresh = try makeOverviewPreviewFrame()
        try await publish(fresh, through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)
        XCTAssertTrue(capture.preview(for: item.handle) === fresh)
        XCTAssertEqual(capture.previewAge(for: item.handle), 0)
    }

    func testWarmIfMissingSkipsAgedCachedPreviewUntilExplicitWarm() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let now = WarmupTestValue<CFTimeInterval>(100)
        capture.currentTime = { now.value }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let item = item(1)
        let first = try makeOverviewPreviewFrame()
        preview.warmIfMissing(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(first, through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)

        now.value += WorkspaceSwipePreview.previewRefreshInterval + 60
        preview.warmIfMissing(source: [item], destination: [], monitor: monitor)
        XCTAssertEqual(driver.streams.count, 1, "Background relayout warmups must not re-capture cached windows")
        XCTAssertTrue(capture.preview(for: item.handle) === first)

        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        let refreshed = try makeOverviewPreviewFrame()
        try await publish(refreshed, through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)
        XCTAssertTrue(capture.preview(for: item.handle) === refreshed)
    }

    func testAdoptedSharedPreviewStartsWithCurrentTimestampInsteadOfImmediatelyStale() async throws {
        let driver = OverviewPreviewTestDriver()
        let donor = driver.makeCapture()
        let receiver = driver.makeCapture()
        defer {
            donor.clear()
            receiver.clear()
            driver.finish()
        }
        let now = WarmupTestValue<CFTimeInterval>(1_000)
        donor.currentTime = { now.value }
        receiver.currentTime = { now.value }
        let item = item(1)
        let request = item.captureRequest(backingScale: 1)
        donor.reconcile(represented: [item.handle], visible: [request], firstFrameOnly: true)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publish(try makeOverviewPreviewFrame(), through: driver.streams[0], into: donor)
        try await driver.waitForStops(1)

        XCTAssertNotNil(receiver.preview(for: item.handle))
        XCTAssertEqual(receiver.previewAge(for: item.handle), 0)
    }

    func testWarmCacheHitKeepsUsedImageAheadOfUnusedImageAtSameBudget() async throws {
        let frames = try (0 ..< 3).map { _ in try makeOverviewPreviewFrame() }
        let driver = OverviewPreviewTestDriver()
        let budget = frames[0].surface.allocationSize * 2
        let capture = driver.makeCapture(maximumRetainedBytes: budget)
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture)
        defer { preview.stop() }
        let first = item(1)
        let reused = item(2)
        let third = item(3)
        preview.warm(source: [first], destination: [reused], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        try await publish(frames[0], through: driver.streams[0], into: capture)
        try await publish(frames[1], through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)
        preview.warm(source: [reused], destination: [], monitor: monitor)
        XCTAssertFalse(capture.hasPendingFirstFrames)
        XCTAssertEqual(driver.streams.count, 2)
        preview.warm(source: [third], destination: [], monitor: monitor)
        try await driver.waitForStarts(3)
        driver.completeAllStarts()
        try await publish(frames[2], through: driver.streams[2], into: capture)
        try await driver.waitForStops(3)
        XCTAssertEqual(capture.cachedByteCount, budget)
        XCTAssertNil(capture.preview(for: first.handle))
        XCTAssertTrue(capture.preview(for: reused.handle) === frames[1])
        XCTAssertTrue(capture.preview(for: third.handle) === frames[2])
        preview.stop()
        capture.releaseCache()
    }

    func testWorldRemovalReleasesAnUnrepresentedSwipePreviewAndRejectsLateFrames() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = makePreview(capture)
        defer { preview.stop() }
        controller.layoutRefreshController.workspaceSwipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController, previewSurface: preview
        )
        defer {
            preview.stop()
            controller.axEventHandler.cleanup()
            controller.layoutRefreshController.resetState()
            controller.axManager.cleanup()
        }
        let workspace = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        var items: [WorkspaceSwipePreview.Item] = []
        for index in 0 ..< 3 {
            let token = WindowToken(pid: 999_971, windowId: 999_972 + index)
            _ = WindowAdmissionTestSupport.track(token, in: workspace, controller: controller)
            items.append(.init(
                handle: try XCTUnwrap(controller.workspaceManager.handle(for: token)),
                frame: CGRect(x: 0, y: 30, width: 800, height: 600)
            ))
        }
        let frames = try (0 ..< 2).map { _ in try makeOverviewPreviewFrame() }
        for index in 0 ..< 2 {
            preview.warm(source: [items[index]], destination: [], monitor: monitor)
            try await driver.waitForStarts(index + 1)
            driver.completeAllStarts()
            try await publish(frames[index], through: driver.streams[index], into: capture)
            try await driver.waitForStops(index + 1)
        }
        XCTAssertTrue(capture.preview(for: items[0].handle) === frames[0])
        controller.workspaceManager.removeWindow(pid: items[0].handle.pid, windowId: items[0].handle.windowId)
        XCTAssertNil(capture.preview(for: items[0].handle))
        XCTAssertEqual(capture.cachedByteCount, frames[1].surface.allocationSize)
        XCTAssertTrue(capture.preview(for: items[1].handle) === frames[1])

        preview.warm(source: [items[2]], destination: [], monitor: monitor)
        try await driver.waitForStarts(3)
        controller.workspaceManager.removeWindow(pid: items[2].handle.pid, windowId: items[2].handle.windowId)
        XCTAssertFalse(capture.hasPendingFirstFrames)
        driver.streams[2].output.offer(frames[0])
        XCTAssertNil(driver.streams[2].output.take())
        XCTAssertNil(capture.preview(for: items[2].handle))
        preview.stop()
        driver.completeAllStarts()
        try await driver.waitForStops(3)
        capture.releaseCache()
    }

    private func makePreview(_ capture: OverviewThumbnailCapture, backingScale: CGFloat = 1) -> WorkspaceSwipePreview {
        WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(), previewCapture: capture, hasCaptureAccess: { true },
            backingScale: { _ in backingScale }
        )
    }

    private var monitor: Monitor {
        Monitor(
            id: .init(displayId: 999), displayId: 999,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 30, width: 1200, height: 750),
            hasNotch: false, name: "Preview warmup test"
        )
    }

    private func item(_ id: Int) -> WorkspaceSwipePreview.Item {
        .init(
            handle: WindowHandle(id: WindowToken(pid: 123, windowId: id)),
            frame: CGRect(x: 50, y: 50, width: 400, height: 300)
        )
    }

    private func publish(
        _ frame: OverviewPreviewFrame,
        through stream: OverviewPreviewTestStream,
        into capture: OverviewThumbnailCapture
    ) async throws {
        let published = expectation(description: "warmup frame published")
        capture.onPreview = { _, preview in if preview === frame { published.fulfill() } }
        stream.output.offer(frame)
        guard await XCTWaiter.fulfillment(of: [published], timeout: failureBound) == .completed else {
            XCTFail("Expected preview publication")
            throw OverviewPreviewTestWaitError.publication
        }
    }

    private final class WarmupTestValue<Value> {
        var value: Value

        init(_ value: Value) {
            self.value = value
        }
    }
}
