// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceSwipeDistantPreviewTests: XCTestCase {
    func testLastVisitedWorkspaceIsCapturedAfterItsNeighborsAndSlides() async throws {
        let rig = try makeRig()
        let target = try XCTUnwrap(rig.workspaces["3"])
        let preparation = try XCTUnwrap(rig.swipe.makePreparation(monitorId: monitor.id, liveFrames: false))
        let adjacent = [preparation.source, preparation.previous, preparation.next].compactMap(\.self)
        XCTAssertFalse(adjacent.contains { $0.id == target.id })
        let adjacentTokens = Set(adjacent.flatMap(\.items).map(\.token))
        XCTAssertGreaterThanOrEqual(adjacentTokens.count, 2)
        let unvisited = ["4", "5"].compactMap { rig.workspaces[$0] }
            .filter { workspace in !adjacent.contains { $0.id == workspace.id } }
        XCTAssertFalse(unvisited.isEmpty)
        let distantTokens = [target.token] + unvisited.map(\.token)

        rig.controller.settings.slideWorkspaceSwitches = true
        rig.controller.hasStartedServices = true
        defer { rig.controller.hasStartedServices = false }
        rig.swipe.warmPreviews()
        await rig.preview.sourceSnapshotTask?.value
        try await publishStreams(0 ..< adjacentTokens.count, rig)
        XCTAssertEqual(Set(rig.driver.streams.prefix(adjacentTokens.count).map(\.request.token)), adjacentTokens)

        for count in 1 ... distantTokens.count {
            let started = adjacentTokens.count + count
            try await rig.driver.waitForStarts(started)
            XCTAssertEqual(
                rig.driver.streams.dropFirst(adjacentTokens.count).map(\.request.token),
                Array(distantTokens.prefix(count))
            )
            try await publishStreams(started - 1 ..< started, rig)
        }
        rig.controller.hasStartedServices = false

        XCTAssertFalse(rig.preview.isWarming)
        XCTAssertTrue(rig.swipe.animateSwitch(to: target.id, on: monitor.id, isNext: true))
        XCTAssertTrue(rig.swipe.hasPresentation)
        XCTAssertEqual(rig.controller.workspaceManager.activeWorkspace(on: monitor.id)?.id, target.id)
    }

    func testKeyboardChainKeepsThePanelWhenTheTargetLacksPictures() async throws {
        let rig = try makeRig()
        let second = try XCTUnwrap(rig.workspaces["2"])
        let target = try XCTUnwrap(rig.workspaces["4"])
        let preparation = try XCTUnwrap(rig.swipe.makePreparation(monitorId: monitor.id, liveFrames: false))
        let neighbors = (preparation.previous?.items ?? []) + (preparation.next?.items ?? [])
        let warmed = Set((preparation.source.items + neighbors).map(\.token))
        XCTAssertTrue(warmed.contains(second.token))
        XCTAssertFalse(warmed.contains(target.token))
        rig.preview.warm(
            source: preparation.source.items, destination: neighbors, monitor: preparation.monitor,
            workingFrame: preparation.frame, sourceWorkspace: preparation.source.id
        )
        try await publishStreams(0 ..< warmed.count, rig)
        XCTAssertTrue(rig.swipe.animateSwitch(to: second.id, on: monitor.id, isNext: true))

        let panel = try XCTUnwrap(rig.preview.panel)
        XCTAssertTrue(rig.swipe.animateSwitch(to: target.id, on: monitor.id, isNext: true))
        XCTAssertTrue(rig.preview.panel === panel)
        XCTAssertTrue(rig.preview.isVisible)
        XCTAssertEqual(rig.swipe.flights[monitor.id]?.timing?.outcome, .placeholder)
        XCTAssertEqual(rig.controller.workspaceManager.activeWorkspace(on: monitor.id)?.id, target.id)
        XCTAssertEqual(rig.driver.streams.count, warmed.count)
    }

    func testDistantWarmsAreOrderedByUseAndKeepTheTimeOfTheLastVisit() throws {
        let ids = (0 ..< 7).map { _ in UUID() }
        var warms = WorkspaceSwipePresentation.DistantWarms()
        for index in 1 ..< 7 {
            warms.visit(
                ids[index], previous: index > 1 ? ids[index - 1] : nil, adjacent: [], occupied: ids,
                at: TimeInterval(index)
            )
        }
        warms.visit(ids[0], previous: ids[6], adjacent: [ids[5]], occupied: ids, at: 7)
        var queued: [UUID] = []
        var times: [TimeInterval?] = []
        while let next = warms.next() {
            queued.append(next.id)
            times.append(next.leftAt)
        }
        XCTAssertEqual(queued, [ids[6], ids[4], ids[3]])
        XCTAssertEqual(times, [7, 5, 4])

        warms.visit(ids[0], previous: ids[6], adjacent: [ids[5]], occupied: ids, at: 8)
        XCTAssertEqual(try XCTUnwrap(warms.next()).leftAt, 7)

        warms.visit(ids[4], previous: ids[0], adjacent: [], occupied: ids, at: 9)
        warms.visit(ids[0], previous: ids[4], adjacent: [], occupied: ids, at: 10)
        let revisited = try XCTUnwrap(warms.next())
        XCTAssertEqual(revisited.id, ids[4])
        XCTAssertEqual(revisited.leftAt, 10)
        warms.cancel()
        XCTAssertFalse(warms.hasPending)
    }

    func testUnusedDistantSlotsGoToOtherOccupiedWorkspaces() {
        let ids = (0 ..< 7).map { _ in UUID() }
        var warms = WorkspaceSwipePresentation.DistantWarms()
        func queued(occupied: [UUID]) -> [UUID] {
            warms.visit(ids[0], previous: ids[4], adjacent: [ids[1], ids[6]], occupied: occupied, at: 1)
            var result: [UUID] = []
            while let next = warms.next() { result.append(next.id) }
            return result
        }
        XCTAssertEqual(queued(occupied: ids), [ids[4], ids[2], ids[3]])
        XCTAssertEqual(queued(occupied: [ids[0], ids[1], ids[5]]), [ids[5]])
    }

    func testDistantCaptureEvictsUnusedPreviewsBeforeAdjacentOnes() async throws {
        let bytes = try frameBytes()
        let rig = try makePreview(maximumRetainedBytes: 3 * bytes)
        let (preview, capture, driver) = (rig.preview, rig.capture, rig.driver)
        let unused = item(1)
        let source = item(2)
        let neighbor = item(3)
        let distant = item(4)
        preview.warm(source: [unused], destination: [], monitor: monitor)
        try await publishStreams(0 ..< 1, driver, capture)
        preview.warm(source: [source], destination: [neighbor], monitor: monitor)
        try await publishStreams(1 ..< 3, driver, capture)

        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: nil, monitor: monitor), .started)
        try await publishStreams(3 ..< 4, driver, capture)

        XCTAssertNil(capture.preview(for: unused.handle))
        for item in [source, neighbor, distant] {
            XCTAssertNotNil(capture.preview(for: item.handle))
        }
        XCTAssertFalse(preview.isWarming)
    }

    func testDistantCaptureStopsWhenTheAdjacentSetFillsTheBudget() async throws {
        let bytes = try frameBytes()
        let rig = try makePreview(maximumRetainedBytes: 2 * bytes)
        let (preview, capture, driver) = (rig.preview, rig.capture, rig.driver)
        let source = item(1)
        let neighbor = item(2)
        preview.warm(source: [source], destination: [neighbor], monitor: monitor)
        try await publishStreams(0 ..< 2, driver, capture)

        XCTAssertEqual(preview.warmDistant([item(3)], recapturingBefore: nil, monitor: monitor), .refused)

        XCTAssertFalse(preview.isWarming)
        XCTAssertEqual(driver.streams.count, 2)
        XCTAssertNotNil(capture.preview(for: source.handle))
        XCTAssertNotNil(capture.preview(for: neighbor.handle))
    }

    func testDistantCaptureSkipsAgedPreviewsUntilTheNextVisit() async throws {
        var now: TimeInterval = 10
        let rig = try makePreview { now }
        let (preview, capture, driver) = (rig.preview, rig.capture, rig.driver)
        let distant = item(2)
        preview.warm(source: [item(1)], destination: [], monitor: monitor)
        try await publishStreams(0 ..< 1, driver, capture)
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: nil, monitor: monitor), .started)
        try await publishStreams(1 ..< 2, driver, capture)

        now = 60
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: nil, monitor: monitor), .upToDate)
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: 10, monitor: monitor), .upToDate)
        XCTAssertEqual(driver.streams.count, 2)
        preview.markDirty(handles: [distant.handle])
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: 10, monitor: monitor), .started)
        try await publishStreams(2 ..< 3, driver, capture)

        now = 120
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: 120, monitor: monitor), .started)
        try await publishStreams(3 ..< 4, driver, capture)
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: 120, monitor: monitor), .upToDate)
    }

    func testInterruptedDistantRefreshIsTakenAgain() async throws {
        var now: TimeInterval = 10
        let rig = try makePreview { now }
        let (preview, capture, driver) = (rig.preview, rig.capture, rig.driver)
        let source = item(1)
        let distant = item(2)
        preview.warm(source: [source], destination: [], monitor: monitor)
        try await publishStreams(0 ..< 1, driver, capture)
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: nil, monitor: monitor), .started)
        try await publishStreams(1 ..< 2, driver, capture)

        now = 60
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: 60, monitor: monitor), .started)
        try await driver.waitForStarts(3)
        preview.warm(source: [source], destination: [], monitor: monitor)
        driver.streams[2].completeStart()
        try await publishStreams(3 ..< 4, driver, capture)
        XCTAssertFalse(preview.isWarming)
        XCTAssertNotNil(capture.preview(for: distant.handle))

        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: 60, monitor: monitor), .started)
        try await publishStreams(4 ..< 5, driver, capture)
        XCTAssertEqual(preview.warmDistant([distant], recapturingBefore: 60, monitor: monitor), .upToDate)
    }
}

extension WorkspaceSwipeDistantPreviewTests {
    private struct PreviewRig {
        let preview: WorkspaceSwipePreview
        let capture: OverviewThumbnailCapture
        let driver: OverviewPreviewTestDriver
    }

    private struct Rig {
        let controller: WMController
        let driver: OverviewPreviewTestDriver
        let capture: OverviewThumbnailCapture
        let preview: WorkspaceSwipePreview
        let swipe: WorkspaceSwipePresentation
        let workspaces: [String: (id: WorkspaceDescriptor.ID, token: WindowToken)]
    }

    private func makeRig() throws -> Rig {
        let rig = try makePreview()
        let (preview, capture, driver) = (rig.preview, rig.capture, rig.driver)
        let controller = WindowAdmissionTestSupport.controller(prefix: "WorkspaceSwipeDistantPreviewTests")
        controller.motionPolicy.animationsEnabled = true
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        let swipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController, previewSurface: preview, mediaTimeProvider: { 10 }
        )
        controller.layoutRefreshController.workspaceSwipe = swipe
        addTeardownBlock { @MainActor in
            swipe.cancelAll(reason: "test")
            preview.stop()
            capture.clear()
            driver.finish()
        }
        controller.niriLayoutHandler.enableNiriLayout()
        let engine = try XCTUnwrap(controller.niriEngine)
        let pid: pid_t = 552_031
        var workspaces: [String: (id: WorkspaceDescriptor.ID, token: WindowToken)] = [:]
        for index in 1 ... 5 {
            let workspace = try XCTUnwrap(manager.workspaceId(for: String(index), createIfMissing: true))
            manager.assignWorkspaceToMonitor(workspace, monitorId: monitor.id)
            let windowId = 552_040 + index
            let token = manager.addWindow(
                AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
                pid: pid, windowId: windowId, to: workspace
            )
            manager.setCachedConstraints(.unconstrained, for: token)
            let node = engine.addWindow(token: token, to: workspace, afterSelection: nil)
            manager.withNiriViewportState(for: workspace) { $0.selectedNodeId = node.id }
            workspaces[String(index)] = (workspace, token)
        }
        let source = try XCTUnwrap(workspaces["1"])
        let target = try XCTUnwrap(workspaces["3"])
        for id in [target.id, source.id] {
            XCTAssertTrue(manager.setActiveWorkspace(id, on: monitor.id))
        }
        XCTAssertEqual(manager.previousWorkspace(on: monitor.id)?.id, target.id)
        let settled = try XCTUnwrap(
            controller.layoutRefreshController.niriHandler
                .settledFrames(in: source.id, visibleOnly: true)?[source.token]
        )
        controller.axManager.confirmFrameWrite(for: source.token.windowId, frame: settled)
        return Rig(
            controller: controller, driver: driver, capture: capture, preview: preview, swipe: swipe,
            workspaces: workspaces
        )
    }

    private func makePreview(
        maximumRetainedBytes: Int = 128 * 1_024 * 1_024, now: @escaping () -> TimeInterval = { 10 }
    ) throws -> PreviewRig {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(
            consumer: .workspaceSwipe, adoptsProvisionalPreviews: false, maximumRetainedBytes: maximumRetainedBytes
        )
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(monitor.frame.width), height: Int(monitor.frame.height),
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let wallpaper = try XCTUnwrap(context.makeImage())
        let cache = OverviewWallpaperCache()
        cache.desktopImageURL = { _ in nil }
        cache.captureWallpaper = { _ in wallpaper }
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(), previewCapture: capture,
            backdrop: WorkspaceSwipeBackdrop(wallpaperCache: cache), hasCaptureAccess: { true },
            captureDisplay: { _, _ in nil }, now: now
        )
        addTeardownBlock { @MainActor in
            preview.stop()
            capture.clear()
            driver.finish()
        }
        return PreviewRig(preview: preview, capture: capture, driver: driver)
    }

    private func publishStreams(_ range: Range<Int>, _ rig: Rig) async throws {
        try await publishStreams(range, rig.driver, rig.capture)
    }

    private func publishStreams(
        _ range: Range<Int>, _ driver: OverviewPreviewTestDriver, _ capture: OverviewThumbnailCapture
    ) async throws {
        for index in range {
            try await driver.waitForStarts(index + 1)
            let stream = driver.streams[index]
            stream.completeStart()
            try await publishWorkspaceSwipeTestFrame(through: stream, into: capture)
            try await driver.waitForStops(index + 1)
        }
    }

    private func frameBytes() throws -> Int {
        try makeWorkspaceSwipeTestFrame(for: item(0).captureRequest(backingScale: monitor.backingScale))
            .surface.allocationSize
    }

    private func item(_ id: Int) -> WorkspaceSwipePreview.Item {
        .init(
            handle: WindowHandle(id: WindowToken(pid: 552_001, windowId: 552_002 + id)),
            frame: CGRect(x: 50, y: 50, width: 400, height: 300)
        )
    }

    private var monitor: Monitor {
        Monitor(
            id: .init(displayId: 997), displayId: 997,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 30, width: 1200, height: 750),
            hasNotch: false, name: "Distant preview test"
        )
    }
}
