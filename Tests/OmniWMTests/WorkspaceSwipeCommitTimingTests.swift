// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class WorkspaceSwipeCommitTimingTests: XCTestCase {
    @MainActor
    private struct Rig {
        let controller: WMController
        let swipe: WorkspaceSwipePresentation
        let monitor: Monitor
        let source: WorkspaceDescriptor.ID
        let third: WorkspaceDescriptor.ID?

        var manager: WorkspaceManager {
            controller.workspaceManager
        }

        var activeId: WorkspaceDescriptor.ID? {
            manager.activeWorkspace(on: monitor.id)?.id
        }

        var isPreviewVisible: Bool {
            swipe.previews[monitor.id]?.isVisible == true
        }
    }

    func testReleaseCommitsTheSwitchBeforeAnyTickAndTheSpringKeepsPresenting() throws {
        let mediaTime = 288_343.0
        let rig = try makeRig { mediaTime }
        let flight = try flickForward(rig)

        XCTAssertEqual(flight.motion.target, 1)
        XCTAssertTrue(flight.committing)
        XCTAssertEqual(flight.phase, .waitingForPlacement)
        XCTAssertEqual(rig.activeId, flight.destination.id)
        XCTAssertNotEqual(rig.activeId, rig.source)
        XCTAssertTrue(rig.isPreviewVisible)
        XCTAssertTrue(rig.swipe.hasDisplayWork(rig.monitor.displayId))

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: mediaTime + 0.01)

        XCTAssertGreaterThan(flight.progress, 0.8)
        XCTAssertLessThan(flight.progress, 1)
        XCTAssertFalse(flight.motionFinished)
        XCTAssertTrue(rig.isPreviewVisible)
        XCTAssertTrue(rig.swipe.hasDisplayWork(rig.monitor.displayId))

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: mediaTime + 1)

        XCTAssertTrue(flight.motionFinished)
        XCTAssertEqual(flight.progress, 1, accuracy: 0.001)
        XCTAssertTrue(rig.isPreviewVisible)
        XCTAssertFalse(rig.swipe.hasDisplayWork(rig.monitor.displayId))
        XCTAssertEqual(rig.activeId, flight.destination.id)
        rig.swipe.didSubmitPlacement(flight)
        XCTAssertFalse(rig.swipe.hasPresentation)
        XCTAssertFalse(rig.isPreviewVisible)
    }

    func testHandoffConfirmedBeforeTheSpringEndsDefersTheCancelUntilTheMotionFinishes() throws {
        let mediaTime = 288_343.0
        let rig = try makeRig { mediaTime }
        let flight = try flickForward(rig)

        rig.swipe.didSubmitPlacement(flight)

        XCTAssertEqual(flight.deferredFinishReason, "completed")
        XCTAssertTrue(rig.swipe.flights[rig.monitor.id] === flight)
        XCTAssertTrue(rig.isPreviewVisible)
        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: mediaTime + 0.01)
        XCTAssertTrue(rig.swipe.hasPresentation)
        XCTAssertTrue(rig.isPreviewVisible)

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: mediaTime + 1)

        XCTAssertFalse(rig.swipe.hasPresentation)
        XCTAssertFalse(rig.isPreviewVisible)
        XCTAssertEqual(rig.activeId, flight.destination.id)
    }

    func testReleaseTowardTheSourceCancelsWithoutSwitching() throws {
        let rig = try makeRig { 1.4 }
        _ = rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1)
        rig.swipe.begin(axis: .vertical, cumulative: 20, timestamp: 1.01)
        rig.swipe.update(cumulative: 70, timestamp: 1.11)

        XCTAssertTrue(rig.swipe.release(timestamp: 1.4, allowFlick: true))

        let flight = try XCTUnwrap(rig.swipe.flight)
        XCTAssertEqual(flight.motion.target, 0)
        XCTAssertFalse(flight.committing)
        XCTAssertEqual(rig.activeId, rig.source)
        XCTAssertTrue(rig.isPreviewVisible)

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 3)

        XCTAssertFalse(rig.swipe.hasPresentation)
        XCTAssertEqual(rig.activeId, rig.source)
    }

    func testChainThatCannotBeAnimatedKeepsThePreviewUntilTheFirstSwitchHandsOff() throws {
        var mediaTime = 1.06
        let rig = try makeRig(thirdWorkspace: true) { mediaTime }
        let third = try XCTUnwrap(rig.third)
        let token = WindowToken(pid: 985_501, windowId: 985_502)
        _ = WindowAdmissionTestSupport.track(token, in: third, controller: rig.controller)
        rig.manager.setLayoutReason(.nativeFullscreen, for: token)
        let first = try forwardSwipe(rig)
        mediaTime = 1.1
        XCTAssertFalse(rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.1))

        XCTAssertTrue(rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.12))

        XCTAssertNil(rig.swipe.flight)
        XCTAssertTrue(rig.swipe.flights[rig.monitor.id] === first)
        XCTAssertEqual(first.phase, .waitingForPlacement)
        XCTAssertEqual(rig.activeId, first.destination.id)
        XCTAssertTrue(rig.isPreviewVisible)

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 3)
        XCTAssertTrue(rig.isPreviewVisible)
        rig.swipe.didSubmitPlacement(first)

        XCTAssertFalse(rig.swipe.hasPresentation)
        XCTAssertFalse(rig.isPreviewVisible)
    }

    func testPresentingAtAnEarlierTimeNeverStepsTheCarriedSpringBackwards() throws {
        var mediaTime = 1.06
        let rig = try makeRig(thirdWorkspace: true) { mediaTime }
        _ = try forwardSwipe(rig)
        mediaTime = 1.1
        XCTAssertFalse(rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.1))
        XCTAssertTrue(rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.12))
        let second = try XCTUnwrap(rig.swipe.flight)
        XCTAssertTrue(second.chained)

        rig.swipe.present(second, at: mediaTime + 0.016)
        let ahead = second.carried
        XCTAssertNotEqual(ahead, .zero)
        rig.swipe.present(second, at: mediaTime)

        XCTAssertEqual(second.carried, ahead)
        XCTAssertEqual(second.lastPresentTime, mediaTime + 0.016)
    }

    func testChainHopKeepsTheDisplayLinkInsteadOfRecreatingIt() throws {
        guard let screen = NSScreen.screens.first, let displayId = screen.displayId else {
            throw MissingTestPrerequisite("No display is available to host a display link")
        }
        var mediaTime = 1.06
        let rig = try makeRig(displayId: displayId, thirdWorkspace: true) { mediaTime }
        let sink = DisplayLinkSink()
        let link = screen.displayLink(target: sink, selector: #selector(DisplayLinkSink.fire(_:)))
        defer { link.invalidate() }
        let refresh = rig.controller.layoutRefreshController
        _ = try forwardSwipe(rig)
        refresh.layoutState.displayLinksByDisplay[displayId] = link
        refresh.performanceCounters = LayoutRefreshController.PerformanceCounters()
        mediaTime = 1.1
        XCTAssertFalse(rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.1))

        XCTAssertTrue(rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.12))

        XCTAssertNotNil(rig.swipe.flight)
        XCTAssertTrue(refresh.layoutState.displayLinksByDisplay[displayId] === link)
        XCTAssertEqual(refresh.performanceCounters?.displayLinksInvalidated, 0)
        rig.swipe.cancelAll(reason: "test-complete")
    }

    private func flickForward(_ rig: Rig) throws -> WorkspaceSwipePresentation.Flight {
        _ = rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1673)
        rig.swipe.begin(axis: .vertical, cumulative: 20, timestamp: 1673.01)
        rig.swipe.update(cumulative: 260, timestamp: 1673.11)
        XCTAssertTrue(rig.swipe.release(timestamp: 1673.4, allowFlick: true))
        return try XCTUnwrap(rig.swipe.flight)
    }

    private func forwardSwipe(_ rig: Rig) throws -> WorkspaceSwipePresentation.Flight {
        _ = rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1)
        rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.01)
        rig.swipe.update(cumulative: -80, timestamp: 1.05)
        XCTAssertTrue(rig.swipe.release(timestamp: 1.06, allowFlick: true))
        let flight = try XCTUnwrap(rig.swipe.flight)
        XCTAssertEqual(flight.motion.target, 1)
        XCTAssertTrue(flight.committing)
        return flight
    }

    private func makeRig(
        displayId: CGDirectDisplayID = 1,
        thirdWorkspace: Bool = false,
        mediaTimeProvider: @escaping () -> TimeInterval
    ) throws -> Rig {
        let controller = WMController(settings: makeSettings(), windowFocusOperations: WindowFocusOperations(
            activateApp: { _ in }, focusSpecificWindow: { _, _, _ in }, raiseWindow: { _ in }
        ))
        controller.motionPolicy.animationsEnabled = true
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let monitor = Monitor(
            id: .init(displayId: displayId), displayId: displayId, frame: frame, visibleFrame: frame,
            hasNotch: false, name: "Swipe commit timing test"
        )
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        let source = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        _ = manager.workspaceId(for: "2", createIfMissing: true)
        var third: WorkspaceDescriptor.ID?
        if thirdWorkspace {
            let created = try XCTUnwrap(manager.workspaceId(for: "3", createIfMissing: true))
            manager.assignWorkspaceToMonitor(created, monitorId: monitor.id)
            third = created
        }
        XCTAssertTrue(manager.setActiveWorkspace(source, on: monitor.id))
        let backdrop = try makeBackdrop()
        let swipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController,
            previewSurface: WorkspaceSwipePreview(
                ownedWindowRegistry: controller.ownedWindowRegistry, backdrop: backdrop, hasCaptureAccess: { true }
            ),
            previewFactory: { controller in
                WorkspaceSwipePreview(
                    ownedWindowRegistry: controller.ownedWindowRegistry, backdrop: backdrop, hasCaptureAccess: { true }
                )
            },
            mediaTimeProvider: mediaTimeProvider
        )
        controller.layoutRefreshController.workspaceSwipe = swipe
        addTeardownBlock { @MainActor in
            swipe.cancelAll(reason: "test")
        }
        return Rig(controller: controller, swipe: swipe, monitor: monitor, source: source, third: third)
    }

    private func makeSettings() -> SettingsStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config"),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(directory: root.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: false
        )
    }

    private func makeBackdrop() throws -> WorkspaceSwipeBackdrop {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1600, height: 900, bitsPerComponent: 8, bytesPerRow: 1600 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        let image = try XCTUnwrap(context.makeImage())
        let wallpaper = OverviewWallpaperCache()
        wallpaper.desktopImageURL = { _ in nil }
        wallpaper.captureWallpaper = { _ in image }
        return WorkspaceSwipeBackdrop(wallpaperCache: wallpaper)
    }
}

private final class DisplayLinkSink: NSObject {
    @objc func fire(_: CADisplayLink) {}
}
