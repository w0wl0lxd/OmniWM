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
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = try makePreview(capture, now: { now })
        defer {
            preview.stop()
            capture.clear()
            driver.finish()
        }
        let handle = WindowHandle(id: WindowToken(pid: 551_001, windowId: 551_002))
        let initial = item(handle, width: 400)
        let resized = item(handle, width: 300)

        preview.warm(source: [initial], destination: [], monitor: monitor)
        try await finishWarmup(driver, capture, stream: 1)

        now = 101
        preview.warm(source: [initial], destination: [], monitor: monitor)
        XCTAssertFalse(preview.isWarming)
        XCTAssertEqual(driver.streams.count, 1)

        preview.markDirty(handles: [handle])
        preview.warm(source: [initial], destination: [], monitor: monitor)
        let refreshed = try await finishWarmup(driver, capture, stream: 2)
        XCTAssertTrue(capture.preview(for: handle) === refreshed)

        preview.warm(source: [resized], destination: [], monitor: monitor)
        let shrunken = try await finishWarmup(driver, capture, stream: 3)
        XCTAssertTrue(capture.preview(for: handle) === shrunken)

        now = 107
        preview.warm(source: [resized], destination: [], monitor: monitor)
        let renewed = try await finishWarmup(driver, capture, stream: 4)
        XCTAssertTrue(capture.preview(for: handle) === renewed)
    }

    func testWarmAndPrefetchRefreshFramesAdoptedFromAnotherConsumer() async throws {
        let driver = OverviewPreviewTestDriver()
        let overview = driver.makeCapture()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = try makePreview(capture)
        defer {
            preview.stop()
            overview.clear()
            capture.clear()
            driver.finish()
        }
        let shown = item(WindowHandle(id: WindowToken(pid: 551_021, windowId: 551_022)))
        let upcoming = item(WindowHandle(id: WindowToken(pid: 551_021, windowId: 551_023)))

        try await seedOverview(overview, driver, matching: shown, stream: 1)
        preview.warm(source: [shown], destination: [], monitor: monitor)
        XCTAssertTrue(preview.isWarming)
        let fresh = try await finishWarmup(driver, capture, stream: 2)
        XCTAssertTrue(capture.preview(for: shown.handle) === fresh)
        XCTAssertFalse(preview.isWarming)

        try await seedOverview(overview, driver, matching: upcoming, stream: 3)
        XCTAssertTrue(preview.begin(source: [shown], destination: [], monitor: monitor))
        preview.prefetch(shown: [shown], upcoming: [upcoming], monitor: monitor)
        try await driver.waitForStarts(5)
        driver.completeAllStarts()
        let stream = try XCTUnwrap(driver.streams.first { $0.request.handle === upcoming.handle })
        let prefetched = try await publishWorkspaceSwipeTestFrame(through: stream, into: capture)
        try await driver.waitForStops(4)

        XCTAssertTrue(capture.preview(for: upcoming.handle) === prefetched)
        XCTAssertEqual(stream.stopCount, 1)
    }

    func testKeyboardSwitchUsesAnOlderSourceWithoutWaitingOrCapturingDuringMotion() async throws {
        var mediaTime: TimeInterval = 10
        let image = try makeImage()
        let fixture = try switchFixture(image: image) { mediaTime }
        let manager = fixture.controller.workspaceManager
        let preparation = try XCTUnwrap(fixture.swipe.makePreparation(monitorId: monitor.id))
        fixture.preview.warm(
            source: preparation.source.items, destination: [], monitor: monitor,
            workingFrame: preparation.frame, sourceWorkspace: fixture.source
        )
        try await finishWarmup(fixture.driver, fixture.capture, stream: 1)

        mediaTime = 30
        XCTAssertTrue(fixture.swipe.animateSwitch(
            to: fixture.destination, on: monitor.id, isNext: true, orElse: { XCTFail("Unexpected cut") }
        ))
        XCTAssertTrue(fixture.swipe.hasPresentation)
        XCTAssertNil(fixture.swipe.pendingSwitches[monitor.id])
        XCTAssertNil(fixture.preview.sourceSnapshotTask)
        XCTAssertFalse(fixture.capture.isPresenting)
        let flight = try XCTUnwrap(fixture.swipe.flights[monitor.id])
        XCTAssertEqual(flight.timing?.sourcePictures?.oldestAge, 20)
        XCTAssertEqual(flight.timing?.outcome, .slide)
        XCTAssertEqual(manager.activeWorkspace(on: monitor.id)?.id, fixture.destination)
    }

    func testIdleWarmupCapturesTheSourceAKeyboardSlidePresents() async throws {
        let image = try makeImage()
        let fixture = try switchFixture(image: image) { 10 }
        fixture.controller.settings.slideWorkspaceSwitches = true
        fixture.controller.hasStartedServices = true
        defer { fixture.controller.hasStartedServices = false }

        fixture.swipe.warmPreviews()
        let snapshot = try XCTUnwrap(fixture.preview.sourceSnapshotTask)
        await snapshot.value
        XCTAssertEqual(fixture.preview.snapshotKey?.workspace, fixture.source)
        try await fixture.driver.waitForStarts(1)
        XCTAssertEqual(fixture.driver.streams.map(\.request.token), [fixture.token])
        fixture.controller.hasStartedServices = false

        XCTAssertTrue(fixture.swipe.animateSwitch(to: fixture.destination, on: monitor.id, isNext: true))
        XCTAssertTrue(fixture.preview.presentedSourceSnapshot as AnyObject? === image)
    }

    func testFastFlickBeginsWhenKeyboardSlidesHoldAnIdleSnapshot() async throws {
        let fixture = try switchFixture(image: makeImage()) { 10 }
        let controller = fixture.controller
        let settled = try XCTUnwrap(
            controller.layoutRefreshController.niriHandler
                .settledFrames(in: fixture.source, visibleOnly: true)?[fixture.token]
        )
        controller.axManager.confirmFrameWrite(for: fixture.token.windowId, frame: settled)
        controller.settings.slideWorkspaceSwitches = true
        controller.hasStartedServices = true
        defer { controller.hasStartedServices = false }
        fixture.swipe.warmPreviews()
        await fixture.preview.sourceSnapshotTask?.value
        XCTAssertNotNil(fixture.preview.sourceSnapshot)
        try await finishWarmup(fixture.driver, fixture.capture, stream: 1)
        controller.hasStartedServices = false

        XCTAssertFalse(fixture.swipe.prepare(monitorId: monitor.id, timestamp: 1))
        XCTAssertNil(fixture.preview.sourceSnapshot)
        XCTAssertNotNil(fixture.preview.sourceSnapshotTask)
        XCTAssertTrue(fixture.swipe.begin(axis: .vertical, cumulative: 20, timestamp: 1.01))
        XCTAssertTrue(fixture.swipe.hasPresentation)
    }

    func testWorldChangeDuringContactRetakesTheSourceSnapshotAndItsGeometry() async throws {
        let outdated = try makeImage()
        let latest = try makeImage()
        let fixture = try switchFixture(image: outdated, laterImages: [makeImage(), latest]) { 10 }
        XCTAssertFalse(fixture.swipe.prepare(monitorId: monitor.id, timestamp: 1))
        await fixture.preview.sourceSnapshotTask?.value
        XCTAssertTrue(fixture.preview.sourceSnapshot?.image === outdated)

        let moved = CGRect(x: 100, y: 100, width: 500, height: 400)
        fixture.controller.axManager.confirmFrameWrite(for: fixture.token.windowId, frame: moved)
        fixture.swipe.markWorkspacePreviewsDirty(workspaceId: fixture.source)
        XCTAssertNil(fixture.preview.sourceSnapshot)
        let superseded = try XCTUnwrap(fixture.preview.sourceSnapshotTask)
        fixture.swipe.windowFrameChanged(UInt32(fixture.token.windowId))
        await superseded.value
        await fixture.preview.sourceSnapshotTask?.value
        XCTAssertTrue(fixture.preview.sourceSnapshot?.image === latest)

        XCTAssertTrue(fixture.swipe.begin(axis: .vertical, cumulative: 20, timestamp: 1.01))
        XCTAssertTrue(fixture.preview.presentedSourceSnapshot as AnyObject? === latest)
        XCTAssertEqual(fixture.swipe.flight?.preparation.source.items.map(\.frame), [moved])
    }

    func testExpiredContactSnapshotIsRetakenOnlyWhenThumbnailsCoverTheSource() async throws {
        var now: TimeInterval = 10
        let expired = try makeImage()
        let renewed = try makeImage()
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = try makePreview(capture, image: expired, laterImages: [renewed], now: { now })
        defer {
            preview.stop()
            capture.clear()
            driver.finish()
        }
        let covered = item(WindowHandle(id: WindowToken(pid: 551_041, windowId: 551_042)))
        let uncovered = item(WindowHandle(id: WindowToken(pid: 551_041, windowId: 551_043)))
        preview.warm(source: [covered], destination: [], monitor: monitor)
        try await finishWarmup(driver, capture, stream: 1)

        preview.captureSource(monitor: monitor)
        await preview.sourceSnapshotTask?.value
        XCTAssertTrue(preview.sourceSnapshot?.image === expired)
        now = 30
        XCTAssertTrue(preview.begin(source: [covered], destination: [], monitor: monitor))
        XCTAssertNil(preview.presentedSourceSnapshot)
        XCTAssertFalse(preview.isVisible)
        await preview.sourceSnapshotTask?.value
        XCTAssertTrue(preview.presentedSourceSnapshot as AnyObject? === renewed)
        XCTAssertTrue(preview.isVisible)
        preview.stop()

        preview.captureSource(monitor: monitor)
        await preview.sourceSnapshotTask?.value
        now = 50
        XCTAssertTrue(preview.begin(source: [uncovered], destination: [], monitor: monitor))
        XCTAssertTrue(preview.presentedSourceSnapshot as AnyObject? === renewed)
    }

    func testExpiredIdleSnapshotYieldsToFreshThumbnails() async throws {
        var now: TimeInterval = 10
        let image = try makeImage()
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = try makePreview(capture, image: image, now: { now })
        defer {
            preview.stop()
            capture.clear()
            driver.finish()
        }
        let source = item(WindowHandle(id: WindowToken(pid: 551_035, windowId: 551_036)))
        preview.captureIdleSourceIfStale(for: [source], monitor: monitor, sourceWorkspace: nil)
        await preview.sourceSnapshotTask?.value
        XCTAssertNotNil(preview.sourceSnapshot)

        now = 30
        preview.warm(source: [source], destination: [], monitor: monitor)
        XCTAssertNil(preview.sourceSnapshot)
        try await finishWarmup(driver, capture, stream: 1)

        XCTAssertTrue(preview.begin(source: [source], destination: [], monitor: monitor))
        XCTAssertNil(preview.presentedSourceSnapshot)
    }

    func testSwipeWaitsForAnOutdatedDestinationPictureAndFadesAnOlderOne() async throws {
        var now: TimeInterval = 10
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = try makePreview(capture, snapshotSleep: { _ in throw CancellationError() }, now: { now })
        defer {
            preview.stop()
            capture.clear()
            driver.finish()
        }
        let destination = item(WindowHandle(id: WindowToken(pid: 551_045, windowId: 551_046)))
        preview.warm(source: [], destination: [destination], monitor: monitor)
        try await finishWarmup(driver, capture, stream: 1)

        now = 50
        XCTAssertTrue(preview.begin(
            source: [], destination: [destination], monitor: monitor, awaitsOutdatedDestination: true
        ))
        XCTAssertFalse(preview.isVisible)
        preview.startPresentationCaptures()
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        try await publishWorkspaceSwipeTestFrame(through: driver.streams[1], into: capture)
        XCTAssertTrue(preview.isVisible)
        let content = try XCTUnwrap(preview.contents[destination.handle]?.first)
        let fadeKey = WorkspaceSwipePreview.Content.refreshFadeKey
        XCTAssertNil(content.layer.animation(forKey: fadeKey))

        now = 60
        // Inspect the transition during publication, before a slow test runner can outlive the fade.
        let onPreview = capture.onPreview
        capture.onPreview = { handle, frame in
            CATransaction.begin()
            defer { CATransaction.commit() }
            onPreview(handle, frame)
            XCTAssertNotNil(content.layer.animation(forKey: fadeKey))
        }
        defer { capture.onPreview = onPreview }
        let renewed = try await publishWorkspaceSwipeTestFrame(through: driver.streams[1], into: capture)
        XCTAssertTrue(content.preview === renewed)
    }

    func testSwipeShowsAnOutdatedDestinationPictureAfterTheWaitLimit() async throws {
        var now: TimeInterval = 10
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = try makePreview(capture, snapshotSleep: { _ in }, now: { now })
        defer {
            preview.stop()
            capture.clear()
            driver.finish()
        }
        let destination = item(WindowHandle(id: WindowToken(pid: 551_047, windowId: 551_048)))
        preview.warm(source: [], destination: [destination], monitor: monitor)
        try await finishWarmup(driver, capture, stream: 1)

        now = 50
        XCTAssertTrue(preview.begin(
            source: [], destination: [destination], monitor: monitor, awaitsOutdatedDestination: true
        ))
        XCTAssertFalse(preview.isVisible)
        await preview.destinationWaitTask?.value
        XCTAssertTrue(preview.isVisible)
    }

    func testKeyboardSwitchReplacesAnOutdatedDestinationPictureWithASilhouette() async throws {
        var mediaTime: TimeInterval = 10
        let fixture = try switchFixture(image: makeImage()) { mediaTime }
        try addDestinationWindow(to: fixture)
        let preparation = try XCTUnwrap(fixture.swipe.makePreparation(monitorId: monitor.id))
        let destination = try XCTUnwrap(preparation.next?.items)
        XCTAssertEqual(destination.count, 1)
        fixture.preview.warm(
            source: preparation.source.items, destination: destination, monitor: monitor,
            workingFrame: preparation.frame, sourceWorkspace: fixture.source
        )
        try await finishWarmups(fixture.driver, fixture.capture, streams: 0 ..< 2)

        mediaTime = 50
        fixture.preview.captureSource(
            monitor: monitor, workingFrame: preparation.frame, sourceWorkspace: fixture.source
        )
        await fixture.preview.sourceSnapshotTask?.value
        XCTAssertNotNil(fixture.preview.sourceSnapshot)
        XCTAssertTrue(fixture.swipe.animateSwitch(to: fixture.destination, on: monitor.id, isNext: true))
        XCTAssertTrue(fixture.swipe.hasPresentation)
        XCTAssertTrue(fixture.preview.isVisible)
        let content = try XCTUnwrap(fixture.preview.contents[destination[0].handle]?.first)
        XCTAssertNil(content.preview)
        XCTAssertNotNil(content.layer.backgroundColor)
        XCTAssertEqual(fixture.swipe.flights[monitor.id]?.timing?.outcome, .placeholder)
    }

    func testShortcutAfterRestWaitsForAFreshPictureAndSlides() async throws {
        let image = try makeImage()
        let fixture = try switchFixture(image: image) { 10 }
        let manager = fixture.controller.workspaceManager
        let sleeper = OverviewPreviewManualSleeper()
        fixture.swipe.pendingSleep = sleeper.sleep
        fixture.controller.settings.slideWorkspaceSwitches = true

        XCTAssertEqual(fixture.controller.commandHandler.performCommand(.workspace(.switchTo(1))), .executed)
        XCTAssertEqual(manager.activeWorkspace(on: monitor.id)?.id, fixture.source)
        XCTAssertEqual(fixture.swipe.pendingSwitchTarget(on: monitor.id), fixture.destination)
        XCTAssertFalse(fixture.swipe.hasPresentation)
        let wait = try XCTUnwrap(fixture.swipe.pendingSwitches[monitor.id]?.task)

        await fixture.preview.sourceSnapshotTask?.value
        sleeper.resumeNext()
        await wait.value
        XCTAssertFalse(fixture.controller.hasPendingWorkspaceSlide)
        XCTAssertTrue(fixture.swipe.hasPresentation)
        XCTAssertTrue(fixture.preview.presentedSourceSnapshot as AnyObject? === image)
        XCTAssertEqual(manager.activeWorkspace(on: monitor.id)?.id, fixture.destination)
    }

    func testShortcutSlidesAPlaceholderAfterTwoFramesIfNoPictureArrives() async throws {
        let fixture = try switchFixture(image: nil) { 10 }
        var sleeps = 0
        fixture.swipe.pendingSleep = { _ in sleeps += 1 }
        fixture.controller.settings.slideWorkspaceSwitches = true

        XCTAssertEqual(fixture.controller.commandHandler.performCommand(.workspace(.switchTo(1))), .executed)
        let wait = try XCTUnwrap(fixture.swipe.pendingSwitches[monitor.id]?.task)
        await wait.value
        XCTAssertLessThanOrEqual(sleeps, 2)
        XCTAssertTrue(fixture.swipe.pendingSwitches.isEmpty)
        XCTAssertTrue(fixture.swipe.hasPresentation)
        XCTAssertEqual(fixture.swipe.flights[monitor.id]?.timing?.outcome, .placeholder)
        XCTAssertEqual(
            fixture.controller.workspaceManager.activeWorkspace(on: monitor.id)?.id, fixture.destination
        )
    }

    func testSecondShortcutRetargetsAWaitingSwitch() async throws {
        let fixture = try switchFixture(image: makeImage()) { 10 }
        let manager = fixture.controller.workspaceManager
        let commands = fixture.controller.commandHandler
        let third = try XCTUnwrap(manager.workspaceId(for: "3", createIfMissing: true))
        manager.assignWorkspaceToMonitor(third, monitorId: monitor.id)
        let sleeper = OverviewPreviewManualSleeper()
        fixture.swipe.pendingSleep = sleeper.sleep
        fixture.controller.settings.slideWorkspaceSwitches = true

        XCTAssertEqual(commands.performCommand(.workspace(.switchTo(1))), .executed)
        let first = try XCTUnwrap(fixture.swipe.pendingSwitches[monitor.id])
        XCTAssertEqual(commands.performCommand(.workspace(.switchTo(2))), .executed)
        let second = try XCTUnwrap(fixture.swipe.pendingSwitches[monitor.id])
        XCTAssertFalse(first === second)
        XCTAssertEqual(second.deadline, first.deadline)
        XCTAssertEqual(fixture.swipe.pendingSwitchTarget(on: monitor.id), third)

        await fixture.preview.sourceSnapshotTask?.value
        sleeper.resumeNext()
        sleeper.resumeNext()
        await second.task?.value
        XCTAssertEqual(manager.activeWorkspace(on: monitor.id)?.id, third)
        fixture.swipe.cancelAll(reason: "test")
    }

    func testReturningToTheSourceDropsAWaitingSwitch() throws {
        let fixture = try switchFixture(image: makeImage()) { 10 }
        let commands = fixture.controller.commandHandler
        fixture.controller.settings.slideWorkspaceSwitches = true

        XCTAssertEqual(commands.performCommand(.workspace(.switchTo(1))), .executed)
        XCTAssertTrue(fixture.controller.hasPendingWorkspaceSlide)
        XCTAssertEqual(commands.performCommand(.workspace(.switchTo(0))), .executed)
        XCTAssertFalse(fixture.controller.hasPendingWorkspaceSlide)
        XCTAssertEqual(fixture.controller.workspaceManager.activeWorkspace(on: monitor.id)?.id, fixture.source)
    }

    func testOtherCommandsAndIPCNeverActOnAWaitingSwitch() throws {
        for source in [CommandHandler.Source.shortcut, .ipc] {
            let fixture = try switchFixture(image: nil) { 10 }
            let commands = fixture.controller.commandHandler
            fixture.controller.settings.slideWorkspaceSwitches = true

            XCTAssertEqual(commands.performCommand(.workspace(.switchTo(1)), source: source), .executed)
            XCTAssertEqual(fixture.controller.hasPendingWorkspaceSlide, source == .shortcut)
            _ = commands.performCommand(.focus(.left))
            XCTAssertFalse(fixture.controller.hasPendingWorkspaceSlide)
            XCTAssertEqual(
                fixture.controller.workspaceManager.activeWorkspace(on: monitor.id)?.id, fixture.destination
            )
        }
    }

    func testKeyboardSwitchDoesNotPresentFramesAdoptedFromAnotherConsumer() async throws {
        let fixture = try switchFixture(image: nil) { 10 }
        let overview = fixture.driver.makeCapture()
        defer { overview.clear() }
        let preparation = try XCTUnwrap(fixture.swipe.makePreparation(monitorId: monitor.id))
        let source = try XCTUnwrap(preparation.source.items.first)
        try await seedOverview(overview, fixture.driver, matching: source, stream: 1)

        XCTAssertTrue(fixture.swipe.animateSwitch(to: fixture.destination, on: monitor.id, isNext: true))
        XCTAssertTrue(fixture.swipe.hasPresentation)
        let content = try XCTUnwrap(fixture.preview.contents[source.handle]?.first)
        XCTAssertNil(content.preview)
        XCTAssertNotNil(content.layer.backgroundColor)
        XCTAssertEqual(fixture.driver.streams.count, 1)
    }

    func testIdleSnapshotFollowsTheActiveWorkspaceOnly() async throws {
        let fixture = try switchFixture(image: makeImage()) { 10 }
        let manager = fixture.controller.workspaceManager
        let inactiveWindowId = 551_083
        _ = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(551_081), windowId: inactiveWindowId),
            pid: 551_081, windowId: inactiveWindowId, to: fixture.destination
        )
        XCTAssertTrue(fixture.swipe.previewSurface(fixture.controller, for: monitor.id) === fixture.preview)

        try await requireIdleSnapshot(fixture)
        fixture.swipe.windowFrameChanged(UInt32(inactiveWindowId))
        fixture.swipe.markWorkspacePreviewsDirty(workspaceId: fixture.destination)
        XCTAssertNotNil(fixture.preview.sourceSnapshot)

        fixture.swipe.windowFrameChanged(UInt32(fixture.token.windowId))
        XCTAssertNil(fixture.preview.sourceSnapshot)

        try await requireIdleSnapshot(fixture)
        fixture.swipe.markWorkspacePreviewsDirty(workspaceId: fixture.source)
        XCTAssertNil(fixture.preview.sourceSnapshot)

        try await requireIdleSnapshot(fixture)
        fixture.preview.remove(token: fixture.token)
        XCTAssertNil(fixture.preview.sourceSnapshot)
    }

    func testHidingAnInactiveWorkspaceReplacesATransientPositionWithTheSettledFrame() throws {
        let fixture = try switchFixture(image: nil) { 10 }
        let controller = fixture.controller
        let manager = controller.workspaceManager
        let refresh = controller.layoutRefreshController
        defer { controller.axManager.cleanup() }
        let settled = try XCTUnwrap(
            refresh.niriHandler.settledFrames(in: fixture.source, visibleOnly: true)?[fixture.token]
        )
        manager.setHiddenState(
            HiddenState(
                proportionalPosition: CGPoint(x: 1, y: 1), referenceMonitorId: monitor.id,
                reason: .layoutTransient(.right)
            ),
            for: fixture.token
        )
        let entry = try XCTUnwrap(manager.entry(for: fixture.token))
        let parked = CGRect(x: monitor.frame.maxX - 1, y: 50, width: 600, height: 500)
        XCTAssertTrue(refresh.hideWindow(
            entry, monitor: monitor, side: .right, reason: .workspaceInactive, observedFrame: parked
        ))

        let updated = try XCTUnwrap(manager.hiddenState(for: fixture.token))
        XCTAssertEqual(updated.reason, .workspaceInactive)
        let expected = refresh.proportionalPosition(topLeft: settled.topLeftCorner, in: monitor.frame)
        XCTAssertEqual(updated.proportionalPosition.x, expected.x, accuracy: 0.001)
        XCTAssertEqual(updated.proportionalPosition.y, expected.y, accuracy: 0.001)

        let preserved = HiddenState(
            proportionalPosition: CGPoint(x: 0.25, y: 0.25), referenceMonitorId: monitor.id,
            reason: .workspaceInactive
        )
        manager.setHiddenState(preserved, for: fixture.token)
        XCTAssertTrue(refresh.hideWindow(
            entry, monitor: monitor, side: .right, reason: .workspaceInactive, observedFrame: parked
        ))
        XCTAssertEqual(manager.hiddenState(for: fixture.token), preserved)
    }

    func testRevealingAnInactiveTilingWindowAppliesTheSettledFrameAndCancelsItsPark() async throws {
        let fixture = try HostedManagementFixture(layout: .niri)
        defer { fixture.close() }
        let hosted = try fixture.open()
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        let refresh = fixture.controller.layoutRefreshController
        let settled = try XCTUnwrap(
            refresh.niriHandler.settledFrames(in: fixture.source, visibleOnly: true)?[hosted.token]
        )
        let offscreen = CGRect(x: 4000, y: 200, width: 320, height: 240)
        let inactive = HiddenState(
            proportionalPosition: CGPoint(x: 1, y: 1), referenceMonitorId: fixture.sourceMonitor.id,
            reason: .workspaceInactive
        )
        XCTAssertTrue(fixture.manager.setFrame(offscreen, for: hosted.token))
        fixture.world.setHiddenState(inactive, for: hosted.token)
        let hostedEntry = try XCTUnwrap(fixture.world.entry(for: hosted.token))

        XCTAssertTrue(refresh.unhideWindow(hostedEntry, monitor: fixture.sourceMonitor))
        XCTAssertNil(fixture.world.hiddenState(for: hosted.token))
        XCTAssertEqual(fixture.manager.frame(for: hosted.token), settled)

        let pid: pid_t = 551_091
        let windowId = 551_092
        let axRef = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId)
        let token = fixture.world.addWindow(axRef, pid: pid, windowId: windowId, to: fixture.source)
        fixture.world.setCachedConstraints(.unconstrained, for: token)
        let engine = try XCTUnwrap(fixture.controller.niriEngine)
        _ = engine.addWindow(token: token, to: fixture.source, afterSelection: nil)
        fixture.world.setHiddenState(inactive, for: token)
        fixture.controller.axManager.markParkPending(.init(pid: pid, window: axRef, frame: offscreen))
        XCTAssertTrue(fixture.controller.axManager.pendingParkWindowIds.contains(windowId))
        let entry = try XCTUnwrap(fixture.world.entry(for: token))

        XCTAssertTrue(refresh.unhideWindow(entry, monitor: fixture.sourceMonitor))
        XCTAssertNil(fixture.world.hiddenState(for: token))
        XCTAssertFalse(fixture.controller.axManager.pendingParkWindowIds.contains(windowId))
    }
}

extension WorkspaceSwipeSwitchFlashTests {
    @MainActor
    private final class DisplayImages {
        private var current: CGImage?
        private var later: [CGImage]

        init(_ first: CGImage?, _ later: [CGImage]) {
            current = first
            self.later = later
        }

        func next() -> CGImage? {
            defer { if !later.isEmpty { current = later.removeFirst() } }
            return current
        }
    }

    private struct SwitchFixture {
        let controller: WMController
        let driver: OverviewPreviewTestDriver
        let capture: OverviewThumbnailCapture
        let preview: WorkspaceSwipePreview
        let swipe: WorkspaceSwipePresentation
        let source: WorkspaceDescriptor.ID
        let destination: WorkspaceDescriptor.ID
        let token: WindowToken
    }

    private func switchFixture(
        image: CGImage?, laterImages: [CGImage] = [], now: @escaping () -> TimeInterval
    ) throws -> SwitchFixture {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let preview = try makePreview(capture, image: image, laterImages: laterImages, now: now)
        let controller = WindowAdmissionTestSupport.controller(prefix: "WorkspaceSwipeSwitchFlashTests")
        controller.motionPolicy.animationsEnabled = true
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        let source = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        let destination = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(manager.setActiveWorkspace(source, on: monitor.id))
        let swipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController, previewSurface: preview, mediaTimeProvider: now
        )
        controller.layoutRefreshController.workspaceSwipe = swipe
        addTeardownBlock { @MainActor in
            swipe.cancelAll(reason: "test")
            preview.stop()
            capture.clear()
            driver.finish()
        }

        controller.niriLayoutHandler.enableNiriLayout()
        let pid: pid_t = 551_031
        let windowId = 551_032
        let token = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid, windowId: windowId, to: source
        )
        manager.setCachedConstraints(.unconstrained, for: token)
        let engine = try XCTUnwrap(controller.niriEngine)
        let node = engine.addWindow(token: token, to: source, afterSelection: nil)
        manager.withNiriViewportState(for: source) { $0.selectedNodeId = node.id }
        controller.axManager.confirmFrameWrite(
            for: windowId, frame: CGRect(x: 50, y: 50, width: 600, height: 500)
        )
        return SwitchFixture(
            controller: controller, driver: driver, capture: capture, preview: preview, swipe: swipe,
            source: source, destination: destination, token: token
        )
    }

    private func addDestinationWindow(to fixture: SwitchFixture) throws {
        let manager = fixture.controller.workspaceManager
        let pid: pid_t = 551_033
        let windowId = 551_034
        let token = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid, windowId: windowId, to: fixture.destination
        )
        manager.setCachedConstraints(.unconstrained, for: token)
        let engine = try XCTUnwrap(fixture.controller.niriEngine)
        let node = engine.addWindow(token: token, to: fixture.destination, afterSelection: nil)
        manager.withNiriViewportState(for: fixture.destination) { $0.selectedNodeId = node.id }
    }

    private func requireIdleSnapshot(_ fixture: SwitchFixture) async throws {
        let handle = try XCTUnwrap(fixture.controller.workspaceManager.handle(for: fixture.token))
        fixture.preview.captureIdleSourceIfStale(
            for: [item(handle)], monitor: monitor, sourceWorkspace: fixture.source
        )
        let snapshot = try XCTUnwrap(fixture.preview.sourceSnapshotTask)
        await snapshot.value
        XCTAssertNotNil(fixture.preview.sourceSnapshot)
    }

    @discardableResult
    private func finishWarmup(
        _ driver: OverviewPreviewTestDriver, _ capture: OverviewThumbnailCapture, stream: Int
    ) async throws -> OverviewPreviewFrame {
        try await driver.waitForStarts(stream)
        driver.completeAllStarts()
        let frame = try await publishWorkspaceSwipeTestFrame(through: driver.streams[stream - 1], into: capture)
        try await driver.waitForStops(stream)
        return frame
    }

    private func finishWarmups(
        _ driver: OverviewPreviewTestDriver, _ capture: OverviewThumbnailCapture, streams: Range<Int>
    ) async throws {
        for index in streams {
            try await driver.waitForStarts(index + 1)
            driver.streams[index].completeStart()
            try await publishWorkspaceSwipeTestFrame(through: driver.streams[index], into: capture)
            try await driver.waitForStops(index + 1)
        }
    }

    private func seedOverview(
        _ overview: OverviewThumbnailCapture, _ driver: OverviewPreviewTestDriver,
        matching item: WorkspaceSwipePreview.Item, stream: Int
    ) async throws {
        let handle = WindowHandle(id: item.token)
        let request = item.captureRequest(backingScale: monitor.backingScale)
        overview.reconcile(
            represented: [handle],
            visible: [OverviewPreviewRequest(
                handle: handle, pixelWidth: request.pixelWidth, pixelHeight: request.pixelHeight
            )],
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: true
        )
        try await finishWarmup(driver, overview, stream: stream)
        overview.clear()
    }

    private func item(_ handle: WindowHandle, width: CGFloat = 400) -> WorkspaceSwipePreview.Item {
        WorkspaceSwipePreview.Item(handle: handle, frame: CGRect(x: 40, y: 40, width: width, height: 300))
    }

    private var monitor: Monitor {
        Monitor(
            id: .init(displayId: 998), displayId: 998,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 30, width: 1200, height: 750),
            hasNotch: false, name: "Switch flash test"
        )
    }

    private func makePreview(
        _ capture: OverviewThumbnailCapture, image: CGImage? = nil, laterImages: [CGImage] = [],
        snapshotSleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping () -> TimeInterval = { 10 }
    ) throws -> WorkspaceSwipePreview {
        let wallpaper = try makeImage()
        let display = DisplayImages(image, laterImages)
        let cache = OverviewWallpaperCache()
        cache.desktopImageURL = { _ in nil }
        cache.captureWallpaper = { _ in wallpaper }
        return WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(), previewCapture: capture,
            backdrop: WorkspaceSwipeBackdrop(wallpaperCache: cache), hasCaptureAccess: { true },
            captureDisplay: { _, _ in display.next() }, snapshotSleep: snapshotSleep, now: now
        )
    }

    private func makeImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 4800,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }
}
