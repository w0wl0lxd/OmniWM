// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceSwipeSwitchFlashTests: XCTestCase {
    func testWarmRefreshesDirtyResizedAndExpiredPreviews() async throws {
        var now: TimeInterval = 100
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: capture,
            backdrop: try makeBackdrop(),
            hasCaptureAccess: { true },
            now: { now },
            freshnessTTL: 5.0
        )
        defer { preview.stop() }

        let handle = WindowHandle(id: WindowToken(pid: 551_001, windowId: 551_002))
        let initial = WorkspaceSwipePreview.Item(
            handle: handle,
            frame: CGRect(x: 40, y: 40, width: 400, height: 300)
        )
        preview.warm(source: [initial], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        let firstFrame = try makeOverviewPreviewFrame(width: 400, height: 300)
        try await publishPreservingCallback(firstFrame, through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)

        // Fresh, clean, same-size warm does not start a new stream.
        now = 101
        preview.warm(source: [initial], destination: [], monitor: monitor)
        XCTAssertEqual(driver.streams.count, 1)

        // Marking dirty forces warm to re-capture even within TTL.
        preview.markDirty(handles: [handle])
        preview.warm(source: [initial], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        let secondFrame = try makeOverviewPreviewFrame(width: 400, height: 300)
        try await publishPreservingCallback(secondFrame, through: driver.streams[1], into: capture)
        try await driver.waitForStops(2)
        XCTAssertTrue(capture.preview(for: handle) === secondFrame)

        // Resizing the window forces warm to re-capture even when clean and within TTL.
        let resized = WorkspaceSwipePreview.Item(
            handle: handle,
            frame: CGRect(x: 40, y: 40, width: 700, height: 300)
        )
        preview.warm(source: [resized], destination: [], monitor: monitor)
        try await driver.waitForStarts(3)
        driver.completeAllStarts()
        let thirdFrame = try makeOverviewPreviewFrame(width: 700, height: 300)
        try await publishPreservingCallback(thirdFrame, through: driver.streams[2], into: capture)
        try await driver.waitForStops(3)
        XCTAssertTrue(capture.preview(for: handle) === thirdFrame)

        // Advancing past freshnessTTL forces warm to refresh.
        now = 107
        preview.warm(source: [resized], destination: [], monitor: monitor)
        try await driver.waitForStarts(4)
        driver.completeAllStarts()
        let fourthFrame = try makeOverviewPreviewFrame(width: 700, height: 300)
        try await publishPreservingCallback(fourthFrame, through: driver.streams[3], into: capture)
        try await driver.waitForStops(4)
        XCTAssertTrue(capture.preview(for: handle) === fourthFrame)
    }

    func testMidFlightPreviewArrivalUpdatesCacheWithoutSnappingSlidingLayer() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: capture,
            backdrop: try makeBackdrop(),
            hasCaptureAccess: { true }
        )
        defer { preview.stop() }

        let item = WorkspaceSwipePreview.Item(
            handle: WindowHandle(id: WindowToken(pid: 551_011, windowId: 551_012)),
            frame: CGRect(x: 40, y: 40, width: 400, height: 300)
        )
        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        let initialFrame = try makeOverviewPreviewFrame(width: 400, height: 300)
        try await publishPreservingCallback(initialFrame, through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)

        XCTAssertTrue(preview.begin(source: [item], destination: [], monitor: monitor))
        XCTAssertTrue(preview.previewContent(for: item.handle) === initialFrame)

        preview.prepare(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        let lateFrame = try makeOverviewPreviewFrame(width: 400, height: 300)
        try await publishPreservingCallback(lateFrame, through: driver.streams[1], into: capture)

        // The cache stores the fresh frame for the next visit, while the mounted sliding
        // layer stays locked to its begin frame to avoid a mid-slide pop.
        XCTAssertTrue(capture.preview(for: item.handle) === lateFrame)
        XCTAssertTrue(preview.previewContent(for: item.handle) === initialFrame)
    }

    func testWarmRejectsStaleSharedPreviewAdoptedFromAnotherConsumer() async throws {
        let driver = OverviewPreviewTestDriver()
        let otherCapture = driver.makeCapture(consumer: .overview)
        let swipeCapture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        defer {
            otherCapture.clear()
            swipeCapture.clear()
            driver.finish()
        }
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: swipeCapture,
            backdrop: try makeBackdrop(),
            hasCaptureAccess: { true }
        )
        defer { preview.stop() }

        let token = WindowToken(pid: 551_021, windowId: 551_022)
        let otherHandle = WindowHandle(id: token)
        let swipeHandle = WindowHandle(id: token)
        let rect = CGRect(x: 40, y: 40, width: 400, height: 300)

        // Seed the overview consumer's cache with an old frame covering the swipe request size.
        otherCapture.reconcile(
            represented: [otherHandle],
            visible: [OverviewPreviewRequest(handle: otherHandle, pixelWidth: 400, pixelHeight: 300)],
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: true
        )
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        let staleOverviewFrame = try makeOverviewPreviewFrame(width: 400, height: 300)
        try await publishPreservingCallback(staleOverviewFrame, through: driver.streams[0], into: otherCapture)
        try await driver.waitForStops(1)
        otherCapture.clear()

        // Warming WorkspaceSwipePreview must NOT drop its capture request due to adopting
        // the stale frame from the other consumer.
        let swipeItem = WorkspaceSwipePreview.Item(handle: swipeHandle, frame: rect)
        preview.warm(source: [swipeItem], destination: [], monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        let freshSwipeFrame = try makeOverviewPreviewFrame(width: 400, height: 300)
        try await publishPreservingCallback(freshSwipeFrame, through: driver.streams[1], into: swipeCapture)
        try await driver.waitForStops(2)

        XCTAssertTrue(swipeCapture.preview(for: swipeHandle) === freshSwipeFrame)
        XCTAssertFalse(preview.isWarming)

        // Prefetch during an active swipe panel must also reject a stale shared frame
        // from another consumer and stop the prefetch stream after its first fresh frame.
        let upcomingToken = WindowToken(pid: 551_021, windowId: 551_023)
        let otherUpcomingHandle = WindowHandle(id: upcomingToken)
        let swipeUpcomingHandle = WindowHandle(id: upcomingToken)
        otherCapture.reconcile(
            represented: [otherUpcomingHandle],
            visible: [OverviewPreviewRequest(handle: otherUpcomingHandle, pixelWidth: 400, pixelHeight: 300)],
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: true
        )
        try await driver.waitForStarts(3)
        driver.completeAllStarts()
        let staleUpcomingFrame = try makeOverviewPreviewFrame(width: 400, height: 300)
        try await publishPreservingCallback(staleUpcomingFrame, through: driver.streams[2], into: otherCapture)
        try await driver.waitForStops(3)
        otherCapture.clear()

        XCTAssertTrue(preview.begin(source: [swipeItem], destination: [], monitor: monitor))
        let upcomingItem = WorkspaceSwipePreview.Item(handle: swipeUpcomingHandle, frame: rect)
        preview.prefetch(shown: [swipeItem], upcoming: [upcomingItem], monitor: monitor)
        // Stream 4 is the continuous stream for shown `swipeItem`; stream 5 is the fresh
        // first-frame-only stream for `upcomingItem` after rejecting the stale shared frame.
        try await driver.waitForStarts(5)
        driver.completeAllStarts()
        let upcomingStream = try XCTUnwrap(driver.streams.first(where: { $0.request.handle === swipeUpcomingHandle }))
        let freshUpcomingFrame = try makeOverviewPreviewFrame(width: 400, height: 300)
        try await publishPreservingCallback(freshUpcomingFrame, through: upcomingStream, into: swipeCapture)
        try await driver.waitForStops(4)

        XCTAssertTrue(swipeCapture.preview(for: swipeUpcomingHandle) === freshUpcomingFrame)
        XCTAssertEqual(upcomingStream.stopCount, 1)
    }

    func testKeyboardSwitchRefusesStaleCachedSourceWithoutFreshSnapshot() async throws {
        var mediaTime: TimeInterval = 10
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture()
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: capture,
            backdrop: try makeBackdrop(),
            hasCaptureAccess: { true },
            now: { mediaTime },
            freshnessTTL: 5.0
        )
        let controller = WindowAdmissionTestSupport.controller(prefix: "WorkspaceSwipeSwitchFlashTests")
        controller.motionPolicy.animationsEnabled = true
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let source = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let destination = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(source, on: monitor.id))
        let swipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController,
            previewSurface: preview,
            mediaTimeProvider: { mediaTime }
        )
        controller.layoutRefreshController.workspaceSwipe = swipe
        defer {
            swipe.cancelAll(reason: "test")
            preview.stop()
            capture.clear()
            driver.finish()
        }

        controller.niriLayoutHandler.enableNiriLayout()
        let pid: pid_t = 551_031
        let windowId = 551_032
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid, windowId: windowId, to: source
        )
        controller.workspaceManager.setCachedConstraints(.unconstrained, for: token)
        let engine = try XCTUnwrap(controller.niriEngine)
        let node = engine.addWindow(token: token, to: source, afterSelection: nil)
        controller.workspaceManager.withNiriViewportState(for: source) { $0.selectedNodeId = node.id }
        controller.axManager.confirmFrameWrite(
            for: windowId, frame: CGRect(x: 50, y: 50, width: 600, height: 500)
        )

        let preparation = try XCTUnwrap(swipe.makePreparation(monitorId: monitor.id))
        preview.warm(source: preparation.source.items, destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publishPreservingCallback(
            try makeOverviewPreviewFrame(width: 600, height: 500),
            through: driver.streams[0],
            into: capture
        )
        try await driver.waitForStops(1)

        // Advance past freshnessTTL so the cached thumbnail is stale and no sourceSnapshot exists.
        mediaTime = 30
        XCTAssertFalse(swipe.animateSwitch(to: destination, on: monitor.id, isNext: true))
        XCTAssertFalse(swipe.hasPresentation)
        XCTAssertEqual(controller.workspaceManager.activeWorkspace(on: monitor.id)?.id, source)

        // Providing a fresh source snapshot allows the keyboard slide to run cleanly.
        preview.setSourceSnapshot(try makeImage())
        XCTAssertTrue(swipe.animateSwitch(to: destination, on: monitor.id, isNext: true))
        XCTAssertTrue(swipe.hasPresentation)
        XCTAssertTrue(preview.hasMountedSourceSnapshot)
        XCTAssertEqual(controller.workspaceManager.activeWorkspace(on: monitor.id)?.id, destination)
    }

    func testExpiredSourceSnapshotIsDroppedBeforeThumbnailFallbackBegin() async throws {
        var mediaTime: CFTimeInterval = 10
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: capture,
            backdrop: try makeBackdrop(),
            hasCaptureAccess: { true },
            now: { mediaTime }
        )
        defer { preview.stop() }

        let handle = WindowHandle(id: WindowToken(pid: 551_035, windowId: 551_036))
        let item = WorkspaceSwipePreview.Item(
            handle: handle,
            frame: CGRect(x: 40, y: 40, width: 600, height: 500)
        )
        preview.setSourceSnapshot(try makeImage())

        // Advance past freshnessTTL so sourceSnapshot expires, then warm a fresh per-window thumbnail.
        mediaTime = 30
        preview.warm(source: [item], destination: [], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publishPreservingCallback(
            try makeOverviewPreviewFrame(width: 600, height: 500),
            through: driver.streams[0],
            into: capture
        )
        try await driver.waitForStops(1)

        XCTAssertTrue(preview.hasFreshSourcePreview(for: [item], monitor: monitor))
        XCTAssertTrue(preview.begin(source: [item], destination: [], monitor: monitor))
        XCTAssertFalse(preview.hasMountedSourceSnapshot)
    }

    func testHandoffShortfallsRejectMissingAndOversizedOrShiftedIncomingWindows() {
        let expected = CGRect(x: 100, y: 100, width: 500, height: 500)
        let incomingItem = WorkspaceSwipePreview.Item(
            handle: WindowHandle(id: WindowToken(pid: 551_041, windowId: 41)),
            frame: expected
        )
        let destination = WorkspaceSwipePresentation.Workspace(id: UUID(), items: [incomingItem])
        let flight = WorkspaceSwipePresentation.Flight(
            preparation: WorkspaceSwipePresentation.Preparation(
                monitor: monitor,
                frame: monitor.visibleFrame,
                source: WorkspaceSwipePresentation.Workspace(id: UUID(), items: []),
                previous: destination,
                next: destination
            ),
            destination: destination,
            axis: .vertical,
            cumulative: 20,
            isNext: true,
            timestamp: 1,
            recognitionMovement: nil
        )
        let handoff = WorkspaceSwipePresentation.Handoff(flight: flight)

        // Missing incoming window must report a shortfall rather than passing.
        XCTAssertEqual(handoff.shortfalls(in: [:]).count, 1)

        // Oversized window (covers 100% of expected, but 2x larger) must still report a shortfall.
        let oversized = CGRect(x: 100, y: 100, width: 1000, height: 500)
        XCTAssertEqual(
            handoff.shortfalls(in: [41: windowInfo(id: 41, appKitFrame: oversized)]).count,
            1
        )

        // 55% overlap shifted frame (previously accepted by >= 0.5) must still report a shortfall.
        let shifted = CGRect(x: 325, y: 100, width: 500, height: 500)
        XCTAssertEqual(
            handoff.shortfalls(in: [41: windowInfo(id: 41, appKitFrame: shifted)]).count,
            1
        )

        // Matching frame passes.
        XCTAssertTrue(handoff.shortfalls(in: [41: windowInfo(id: 41, appKitFrame: expected)]).isEmpty)
    }

    func testHideWorkspaceInactiveReplacesTransientProportionalPositionWithSettledFrame() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "WorkspaceSwipeSwitchFlashTests")
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspace1 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let workspace2 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspace1, on: monitor.id))
        controller.niriLayoutHandler.enableNiriLayout()

        let pid: pid_t = 551_051
        let windowId = 551_052
        let axRef = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId)
        let token = controller.workspaceManager.addWindow(axRef, pid: pid, windowId: windowId, to: workspace1)
        controller.workspaceManager.setCachedConstraints(.unconstrained, for: token)
        let engine = try XCTUnwrap(controller.niriEngine)
        let node = engine.addWindow(token: token, to: workspace1, afterSelection: nil)
        controller.workspaceManager.withNiriViewportState(for: workspace1) { $0.selectedNodeId = node.id }

        let settled = try XCTUnwrap(
            controller.layoutRefreshController.niriHandler.settledFrames(in: workspace1, visibleOnly: true)?[token]
        )

        // Seed a stale layout-transient hidden state with a wrong proportionalPosition (1.0, 1.0).
        controller.workspaceManager.setHiddenState(
            HiddenState(
                proportionalPosition: CGPoint(x: 1.0, y: 1.0),
                referenceMonitorId: monitor.id,
                reason: .layoutTransient(.right)
            ),
            for: token
        )
        let entry = try XCTUnwrap(controller.workspaceManager.entry(for: token))
        XCTAssertTrue(controller.layoutRefreshController.hideWindow(
            entry,
            monitor: monitor,
            side: .right,
            reason: .workspaceInactive,
            observedFrame: CGRect(x: monitor.frame.maxX - 1, y: 50, width: 600, height: 500)
        ))

        let updated = try XCTUnwrap(controller.workspaceManager.hiddenState(for: token))
        XCTAssertEqual(updated.reason, .workspaceInactive)
        let expectedProportional = controller.layoutRefreshController.proportionalPosition(
            topLeft: settled.topLeftCorner,
            in: monitor.frame
        )
        XCTAssertEqual(updated.proportionalPosition.x, expectedProportional.x, accuracy: 0.001)
        XCTAssertEqual(updated.proportionalPosition.y, expectedProportional.y, accuracy: 0.001)

        // Preserves existing workspaceInactive proportionalPosition when already hidden as workspaceInactive.
        let preserved = HiddenState(
            proportionalPosition: CGPoint(x: 0.25, y: 0.25),
            referenceMonitorId: monitor.id,
            reason: .workspaceInactive
        )
        controller.workspaceManager.setHiddenState(preserved, for: token)
        XCTAssertTrue(controller.layoutRefreshController.hideWindow(
            entry,
            monitor: monitor,
            side: .right,
            reason: .workspaceInactive,
            observedFrame: CGRect(x: monitor.frame.maxX - 1, y: 50, width: 600, height: 500)
        ))
        XCTAssertEqual(controller.workspaceManager.hiddenState(for: token), preserved)

        XCTAssertNotEqual(workspace1, workspace2)
    }

    func testDuplicateHandlesOnTwoWorkspaceMonitorDoNotCrashReconcile() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        defer {
            capture.clear()
            driver.finish()
        }
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: capture,
            backdrop: try makeBackdrop(),
            hasCaptureAccess: { true }
        )
        defer { preview.stop() }

        let neighborHandle = WindowHandle(id: WindowToken(pid: 551_061, windowId: 551_062))
        let neighborItem = WorkspaceSwipePreview.Item(
            handle: neighborHandle,
            frame: CGRect(x: 40, y: 40, width: 500, height: 400)
        )
        // On a 2-workspace monitor with cycle wrap-around, previous + next passes duplicate handles.
        preview.warm(source: [], destination: [neighborItem, neighborItem], monitor: monitor)
        try await driver.waitForStarts(1)
        XCTAssertEqual(driver.streams.count, 1)
        driver.completeAllStarts()
        let frame = try makeOverviewPreviewFrame(width: 500, height: 400)
        try await publishPreservingCallback(frame, through: driver.streams[0], into: capture)
        try await driver.waitForStops(1)

        preview.prepare(source: [], destination: [neighborItem, neighborItem], monitor: monitor)
        try await driver.waitForStarts(2)
        XCTAssertEqual(driver.streams.count, 2)
        driver.completeAllStarts()
        XCTAssertTrue(preview.begin(source: [], destination: [neighborItem], monitor: monitor))

        let upcomingHandle = WindowHandle(id: WindowToken(pid: 551_061, windowId: 551_063))
        let upcomingItem = WorkspaceSwipePreview.Item(
            handle: upcomingHandle,
            frame: CGRect(x: 40, y: 40, width: 500, height: 400)
        )
        preview.prefetch(shown: [neighborItem], upcoming: [upcomingItem, upcomingItem], monitor: monitor)
        try await driver.waitForStarts(3)
        XCTAssertEqual(driver.streams.count, 3)
        driver.completeAllStarts()
    }

    func testPrepareAndKeyboardSwitchRejectStaleSharedPreviewAdoptedFromAnotherConsumer() async throws {
        let driver = OverviewPreviewTestDriver()
        let otherCapture = driver.makeCapture(consumer: .overview)
        let swipeCapture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: swipeCapture,
            backdrop: try makeBackdrop(),
            hasCaptureAccess: { true }
        )
        let controller = WindowAdmissionTestSupport.controller(prefix: "WorkspaceSwipeSwitchFlashTests")
        controller.motionPolicy.animationsEnabled = true
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let source = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let destination = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(source, on: monitor.id))
        let swipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController,
            previewSurface: preview
        )
        controller.layoutRefreshController.workspaceSwipe = swipe
        defer {
            swipe.cancelAll(reason: "test")
            preview.stop()
            otherCapture.clear()
            swipeCapture.clear()
            driver.finish()
        }

        controller.niriLayoutHandler.enableNiriLayout()
        let pid: pid_t = 551_071
        let windowId = 551_072
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid, windowId: windowId, to: source
        )
        controller.workspaceManager.setCachedConstraints(.unconstrained, for: token)
        let engine = try XCTUnwrap(controller.niriEngine)
        let node = engine.addWindow(token: token, to: source, afterSelection: nil)
        controller.workspaceManager.withNiriViewportState(for: source) { $0.selectedNodeId = node.id }
        let sourceRect = CGRect(x: 50, y: 50, width: 600, height: 500)
        controller.axManager.confirmFrameWrite(for: windowId, frame: sourceRect)

        // Seed another consumer (Overview) with a stale frame on the shared coordinator.
        let otherHandle = WindowHandle(id: token)
        otherCapture.reconcile(
            represented: [otherHandle],
            visible: [OverviewPreviewRequest(handle: otherHandle, pixelWidth: 600, pixelHeight: 500)],
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: true
        )
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publishPreservingCallback(
            try makeOverviewPreviewFrame(width: 600, height: 500),
            through: driver.streams[0],
            into: otherCapture
        )
        try await driver.waitForStops(1)
        otherCapture.clear()

        // Keyboard switch without a fresh swipe warmup or sourceSnapshot must refuse the switch
        // without starting or adopting streams.
        XCTAssertFalse(swipe.animateSwitch(to: destination, on: monitor.id, isNext: true))
        XCTAssertEqual(driver.streams.count, 1)

        // Even if prepare() runs and adopts the shared frame into previewCache, freshness must
        // mark that adopted frame dirty rather than treating it as freshly captured.
        let preparation = try XCTUnwrap(swipe.makePreparation(monitorId: monitor.id))
        preview.prepare(source: preparation.source.items, destination: [], monitor: monitor)
        XCTAssertFalse(preview.hasFreshSourcePreview(for: preparation.source.items, monitor: monitor))
    }

    func testSourceSnapshotInvalidatesOnActiveWorkspaceMutationsAndSurvivesInactiveWindowMoves() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: capture,
            backdrop: try makeBackdrop(),
            hasCaptureAccess: { true }
        )
        let controller = WindowAdmissionTestSupport.controller(prefix: "WorkspaceSwipeSwitchFlashTests")
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspace1 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let workspace2 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspace1, on: monitor.id))
        let swipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController,
            previewSurface: preview
        )
        controller.layoutRefreshController.workspaceSwipe = swipe
        defer {
            swipe.cancelAll(reason: "test")
            preview.stop()
            capture.clear()
            driver.finish()
        }

        _ = swipe.previewSurface(controller, for: monitor.id)
        let activeWindowId = 551_082
        let inactiveWindowId = 551_083
        let activeToken = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(551_081), windowId: activeWindowId),
            pid: 551_081, windowId: activeWindowId, to: workspace1
        )
        let inactiveToken = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(551_081), windowId: inactiveWindowId),
            pid: 551_081, windowId: inactiveWindowId, to: workspace2
        )
        let activeHandle = try XCTUnwrap(controller.workspaceManager.handle(for: activeToken))
        let inactiveHandle = try XCTUnwrap(controller.workspaceManager.handle(for: inactiveToken))
        let rect = CGRect(x: 40, y: 40, width: 400, height: 300)
        let activeItem = WorkspaceSwipePreview.Item(handle: activeHandle, frame: rect)
        let inactiveItem = WorkspaceSwipePreview.Item(handle: inactiveHandle, frame: rect)

        // Warm only the inactive window so it exists in freshness while activeHandle does not.
        preview.warm(source: [], destination: [inactiveItem], monitor: monitor)
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        try await publishPreservingCallback(
            try makeOverviewPreviewFrame(width: 400, height: 300),
            through: driver.streams[0],
            into: capture
        )
        try await driver.waitForStops(1)

        preview.setSourceSnapshot(try makeImage())
        XCTAssertTrue(preview.hasFreshSourcePreview(for: [activeItem], monitor: monitor))

        // Parking/moving a window on an inactive workspace marks that window dirty without
        // dropping the active workspace's sourceSnapshot.
        swipe.windowFrameChanged(UInt32(inactiveWindowId))
        XCTAssertTrue(preview.hasFreshSourcePreview(for: [activeItem], monitor: monitor))

        // Moving a window on the active workspace drops sourceSnapshot even before activeHandle
        // has a per-window freshness entry.
        swipe.windowFrameChanged(UInt32(activeWindowId))
        XCTAssertFalse(preview.hasFreshSourcePreview(for: [activeItem], monitor: monitor))

        // Layout invalidation on the active workspace also drops sourceSnapshot.
        preview.setSourceSnapshot(try makeImage())
        XCTAssertTrue(preview.hasFreshSourcePreview(for: [activeItem], monitor: monitor))
        swipe.markWorkspacePreviewsDirty(workspaceId: workspace1)
        XCTAssertFalse(preview.hasFreshSourcePreview(for: [activeItem], monitor: monitor))

        // Removing a token while idle also drops sourceSnapshot.
        preview.setSourceSnapshot(try makeImage())
        XCTAssertTrue(preview.hasFreshSourcePreview(for: [activeItem], monitor: monitor))
        preview.remove(token: activeToken)
        XCTAssertFalse(preview.hasFreshSourcePreview(for: [activeItem], monitor: monitor))
    }

    func testUnhideWorkspaceInactiveTilingWindowAppliesSettledFrameAndCancelsPendingPark() async throws {
        let fixture = try HostedManagementFixture(layout: .niri)
        defer { fixture.close() }
        let hosted = try fixture.open()
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let settledHosted = try XCTUnwrap(
            fixture.controller.layoutRefreshController.niriHandler
                .settledFrames(in: fixture.source, visibleOnly: true)?[hosted.token]
        )
        let staleOffscreen = CGRect(x: 4000, y: 200, width: 320, height: 240)
        XCTAssertTrue(fixture.manager.setFrame(staleOffscreen, for: hosted.token))
        fixture.world.setHiddenState(
            HiddenState(
                proportionalPosition: CGPoint(x: 1.0, y: 1.0),
                referenceMonitorId: fixture.sourceMonitor.id,
                reason: .workspaceInactive
            ),
            for: hosted.token
        )
        let hostedEntry = try XCTUnwrap(fixture.world.entry(for: hosted.token))
        XCTAssertTrue(fixture.controller.layoutRefreshController.unhideWindow(
            hostedEntry,
            monitor: fixture.sourceMonitor
        ))
        XCTAssertNil(fixture.world.hiddenState(for: hosted.token))
        XCTAssertEqual(fixture.manager.frame(for: hosted.token), settledHosted)

        // External AX tiling window also cancels any pending park job and clears hiddenState.
        let pid: pid_t = 551_091
        let windowId = 551_092
        let axRef = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId)
        let axToken = fixture.world.addWindow(axRef, pid: pid, windowId: windowId, to: fixture.source)
        defer { fixture.controller.axManager.cleanup() }
        fixture.world.setCachedConstraints(.unconstrained, for: axToken)
        let engine = try XCTUnwrap(fixture.controller.niriEngine)
        _ = engine.addWindow(token: axToken, to: fixture.source, afterSelection: nil)
        fixture.world.setHiddenState(
            HiddenState(
                proportionalPosition: CGPoint(x: 1.0, y: 1.0),
                referenceMonitorId: fixture.sourceMonitor.id,
                reason: .workspaceInactive
            ),
            for: axToken
        )
        fixture.controller.axManager.markParkPending(
            .init(pid: pid, window: axRef, frame: staleOffscreen)
        )
        XCTAssertTrue(fixture.controller.axManager.pendingParkWindowIds.contains(windowId))
        let axEntry = try XCTUnwrap(fixture.world.entry(for: axToken))
        XCTAssertTrue(fixture.controller.layoutRefreshController.unhideWindow(
            axEntry,
            monitor: fixture.sourceMonitor
        ))
        XCTAssertNil(fixture.world.hiddenState(for: axToken))
        XCTAssertFalse(fixture.controller.axManager.pendingParkWindowIds.contains(windowId))
    }

    private var monitor: Monitor {
        Monitor(
            id: .init(displayId: 998),
            displayId: 998,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 30, width: 1200, height: 750),
            hasNotch: false,
            name: "Switch flash test"
        )
    }

    private func windowInfo(id: UInt32, appKitFrame: CGRect) -> WindowServerInfo {
        WindowServerInfo(id: id, pid: 551_041, level: 0, frame: ScreenCoordinateSpace.toWindowServer(rect: appKitFrame))
    }

    private func makeBackdrop() throws -> WorkspaceSwipeBackdrop {
        let image = try makeImage()
        let cache = OverviewWallpaperCache()
        cache.desktopImageURL = { _ in nil }
        cache.captureWallpaper = { _ in image }
        return WorkspaceSwipeBackdrop(wallpaperCache: cache)
    }

    private func makeImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 4800,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }

    private func publishPreservingCallback(
        _ frame: OverviewPreviewFrame,
        through stream: OverviewPreviewTestStream,
        into capture: OverviewThumbnailCapture
    ) async throws {
        let previous = capture.onPreview
        let published = expectation(description: "frame published")
        capture.onPreview = { handle, preview in
            previous(handle, preview)
            if preview === frame { published.fulfill() }
        }
        defer { capture.onPreview = previous }
        stream.output.offer(frame)
        guard await XCTWaiter.fulfillment(of: [published], timeout: failureBound) == .completed else {
            XCTFail("Expected preview publication")
            throw OverviewPreviewTestWaitError.publication
        }
    }
}
