// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceSwipeSnapshotDeadlineTests: XCTestCase {
    func testDroppedCompletionFailsWithoutAnError() async {
        let outcome = await WorkspaceSwipeSnapshotReply<Int>.outcome(until: .now + .seconds(60)) { _ in }
        guard case .failed(nil) = outcome else { return XCTFail("Expected a failure, got \(outcome)") }
    }

    func testRetainedCompletionTimesOutAndIgnoresALateAnswer() async {
        let pending = PendingReplies<Int>()
        let outcome = await WorkspaceSwipeSnapshotReply<Int>.outcome(until: .now + .milliseconds(20)) {
            pending.completions.append($0)
        }
        guard case .timedOut = outcome else { return XCTFail("Expected a timeout, got \(outcome)") }
        pending.completions.first?(1, nil)
        pending.completions.removeAll()
    }

    func testCancellationReturnsWhileTheCompletionIsRetained() async {
        let pending = PendingReplies<Int>()
        let request = Task {
            let outcome = await WorkspaceSwipeSnapshotReply<Int>.outcome(until: .now + .seconds(60)) {
                pending.completions.append($0)
            }
            guard case .cancelled = outcome else { return false }
            return true
        }
        request.cancel()
        let isCancelled = await request.value
        XCTAssertTrue(isCancelled)
    }

    func testFirstAnswerWins() async {
        let outcome = await WorkspaceSwipeSnapshotReply<Int>.outcome(until: .now + .seconds(60)) { completion in
            completion(7, nil)
            completion(nil, CancellationError())
        }
        guard case .value(7) = outcome else { return XCTFail("Expected the first answer, got \(outcome)") }
    }

    func testOnlyATimeoutRecordsTheTimeoutFallback() {
        let recorder = FallbackFiringRecorder.shared
        let timeouts = recorder.count(.capture, "workspaceSwipeSnapshotTimeout")
        let failures = recorder.count(.capture, "workspaceSwipeSnapshotException")

        XCTAssertNil(WorkspaceSwipeDisplaySnapshot.value(of: WorkspaceSwipeSnapshotOutcome<Int>.cancelled))
        XCTAssertEqual(recorder.count(.capture, "workspaceSwipeSnapshotTimeout"), timeouts)
        XCTAssertEqual(recorder.count(.capture, "workspaceSwipeSnapshotException"), failures)

        XCTAssertNil(WorkspaceSwipeDisplaySnapshot.value(of: WorkspaceSwipeSnapshotOutcome<Int>.timedOut))
        XCTAssertEqual(recorder.count(.capture, "workspaceSwipeSnapshotTimeout"), timeouts + 1)
        XCTAssertEqual(recorder.count(.capture, "workspaceSwipeSnapshotException"), failures)

        XCTAssertNil(WorkspaceSwipeDisplaySnapshot.value(of: WorkspaceSwipeSnapshotOutcome<Int>.failed(nil)))
        XCTAssertEqual(recorder.count(.capture, "workspaceSwipeSnapshotTimeout"), timeouts + 1)
        XCTAssertEqual(recorder.count(.capture, "workspaceSwipeSnapshotException"), failures + 1)
    }

    func testTimedOutSnapshotRequestsTheSourceWindowsAndFreesItsReservation() async throws {
        let pending = PendingReplies<CGImage>()
        let rig = try makeRig(pending, timeout: .milliseconds(20), sleep: { _ in throw CancellationError() })
        let source = item(1)
        let destination = item(2)

        rig.preview.captureSource(monitor: monitor)
        let snapshot = try XCTUnwrap(rig.preview.sourceSnapshotTask)
        rig.preview.warm(source: [source], destination: [destination], monitor: monitor)
        await snapshot.value

        XCTAssertNil(rig.preview.sourceSnapshotTask)
        XCTAssertNil(rig.preview.sourceSnapshot)
        XCTAssertEqual(pending.completions.count, 1)
        try await rig.driver.waitForStarts(2)
        XCTAssertEqual(Set(rig.driver.streams.map(\.request.token)), [source.token, destination.token])
        rig.driver.completeAllStarts()
        for stream in rig.driver.streams {
            try await publishWorkspaceSwipeTestFrame(through: stream, into: rig.capture)
        }
        try await rig.driver.waitForStops(2)
        XCTAssertEqual(rig.capture.budgetUsage.reservedBytes, 0)
    }

    func testStoppingFreesTheReservationOfAPendingSnapshot() async throws {
        let pending = PendingReplies<CGImage>()
        let rig = try makeRig(pending, timeout: .seconds(60), sleep: { _ in throw CancellationError() })
        let entered = expectation(description: "Source snapshot capture entered")
        pending.onAppend = { entered.fulfill() }

        rig.preview.captureSource(monitor: monitor)
        let snapshot = try XCTUnwrap(rig.preview.sourceSnapshotTask)
        await fulfillment(of: [entered], timeout: failureBound)
        XCTAssertGreaterThan(rig.capture.budgetUsage.reservedBytes, 0)

        rig.preview.stop()
        await snapshot.value
        XCTAssertEqual(rig.capture.budgetUsage.reservedBytes, 0)
    }

    func testSlowSnapshotRequestsTheSourceWindowsAndStillLands() async throws {
        let pending = PendingReplies<CGImage>()
        let sleeper = ManualSleeper()
        let rig = try makeRig(pending, timeout: .seconds(60), sleep: { try await sleeper.sleep(for: $0) })
        let source = item(1)
        let destination = item(2)

        rig.preview.captureSource(monitor: monitor)
        let snapshot = try XCTUnwrap(rig.preview.sourceSnapshotTask)
        rig.preview.warm(source: [source], destination: [destination], monitor: monitor)
        try await rig.driver.waitForStarts(1)
        await sleeper.waitForPendingSleeps(1)
        XCTAssertEqual(sleeper.requestedDurations, [WorkspaceSwipePreview.slowSnapshotDelay])
        XCTAssertEqual(rig.driver.streams.map(\.request.token), [destination.token])

        sleeper.resumeNext()
        try await rig.driver.waitForStarts(2)
        XCTAssertEqual(rig.driver.streams.map(\.request.token), [destination.token, source.token])
        XCTAssertNotNil(rig.preview.sourceSnapshotTask)

        rig.preview.warm(source: [source], destination: [destination], monitor: monitor)
        XCTAssertEqual(rig.driver.streams.map(\.stopCount), [0, 0])

        let image = try makeImage(width: 2400, height: 1500)
        try XCTUnwrap(pending.completions.first)(image, nil)
        await snapshot.value
        XCTAssertTrue(rig.preview.sourceSnapshot?.image === image)
    }
}

extension WorkspaceSwipeSnapshotDeadlineTests {
    @MainActor
    private final class PendingReplies<Value> {
        var completions: [WorkspaceSwipeSnapshotReply<Value>.Completion] = [] {
            didSet { if completions.count > oldValue.count { onAppend() } }
        }

        var onAppend: () -> Void = {}
    }

    private struct Rig {
        let preview: WorkspaceSwipePreview
        let capture: OverviewThumbnailCapture
        let driver: OverviewPreviewTestDriver
    }

    private func makeRig(
        _ pending: PendingReplies<CGImage>, timeout: Duration,
        sleep: @escaping @MainActor (Duration) async throws -> Void
    ) throws -> Rig {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let wallpaper = try makeImage(width: 12, height: 8)
        let cache = OverviewWallpaperCache()
        cache.desktopImageURL = { _ in nil }
        cache.captureWallpaper = { _ in wallpaper }
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(), previewCapture: capture,
            backdrop: WorkspaceSwipeBackdrop(wallpaperCache: cache), hasCaptureAccess: { true },
            captureDisplay: { _, _ in
                let outcome = await WorkspaceSwipeSnapshotReply<CGImage>.outcome(until: .now + timeout) {
                    pending.completions.append($0)
                }
                return WorkspaceSwipeDisplaySnapshot.value(of: outcome)
            },
            snapshotSleep: sleep
        )
        addTeardownBlock { @MainActor in
            pending.completions.removeAll()
            preview.stop()
            capture.clear()
            driver.finish()
        }
        return Rig(preview: preview, capture: capture, driver: driver)
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }

    private func item(_ id: Int) -> WorkspaceSwipePreview.Item {
        .init(
            handle: WindowHandle(id: WindowToken(pid: 553_001, windowId: 553_002 + id)),
            frame: CGRect(x: 50, y: 50, width: 400, height: 300)
        )
    }

    private var monitor: Monitor {
        Monitor(
            id: .init(displayId: 996), displayId: 996,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 30, width: 1200, height: 750),
            hasNotch: false, backingScale: 2, name: "Snapshot deadline test"
        )
    }
}
