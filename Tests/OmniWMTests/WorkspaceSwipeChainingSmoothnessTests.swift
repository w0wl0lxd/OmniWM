// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class WorkspaceSwipeChainingSmoothnessTests: XCTestCase {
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

    func testChainFallbackSwallowsGestureAndKeepsPreviewUntilFirstSwitchHandsOff() throws {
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
        XCTAssertTrue(rig.swipe.hasDisplayWork(rig.monitor.displayId))

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 3)
        XCTAssertTrue(first.motionFinished)
        XCTAssertTrue(rig.isPreviewVisible)
        rig.swipe.didSubmitPlacement(first)

        XCTAssertFalse(rig.swipe.hasPresentation)
        XCTAssertFalse(rig.isPreviewVisible)
    }

    func testChainFallbackKeepsDisplayLinkAliveForPredecessorSpring() throws {
        guard let screen = NSScreen.screens.first, let displayId = screen.displayId else {
            throw MissingTestPrerequisite("No display is available to host a display link")
        }
        var mediaTime = 1.06
        let rig = try makeRig(displayId: displayId, thirdWorkspace: true) { mediaTime }
        let third = try XCTUnwrap(rig.third)
        let token = WindowToken(pid: 985_511, windowId: 985_512)
        _ = WindowAdmissionTestSupport.track(token, in: third, controller: rig.controller)
        rig.manager.setLayoutReason(.nativeFullscreen, for: token)
        let sink = ChainingDisplayLinkSink()
        let link = screen.displayLink(target: sink, selector: #selector(ChainingDisplayLinkSink.fire(_:)))
        defer { link.invalidate() }
        let refresh = rig.controller.layoutRefreshController
        let first = try forwardSwipe(rig)
        refresh.layoutState.displayLinksByDisplay[displayId] = link
        refresh.performanceCounters = LayoutRefreshController.PerformanceCounters()
        mediaTime = 1.1
        XCTAssertFalse(rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.1))

        XCTAssertTrue(rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.12))

        XCTAssertTrue(rig.swipe.flights[rig.monitor.id] === first)
        XCTAssertTrue(rig.isPreviewVisible)
        XCTAssertTrue(refresh.layoutState.displayLinksByDisplay[displayId] === link)
        XCTAssertEqual(refresh.performanceCounters?.displayLinksInvalidated, 0)
        rig.swipe.cancelAll(reason: "test-complete")
    }

    func testChainHopKeepsDisplayLinkInsteadOfRecreatingIt() throws {
        guard let screen = NSScreen.screens.first, let displayId = screen.displayId else {
            throw MissingTestPrerequisite("No display is available to host a display link")
        }
        var mediaTime = 1.06
        let rig = try makeRig(displayId: displayId, thirdWorkspace: true) { mediaTime }
        let sink = ChainingDisplayLinkSink()
        let link = screen.displayLink(target: sink, selector: #selector(ChainingDisplayLinkSink.fire(_:)))
        defer { link.invalidate() }
        let refresh = rig.controller.layoutRefreshController
        _ = try forwardSwipe(rig)
        refresh.layoutState.displayLinksByDisplay[displayId] = link
        refresh.performanceCounters = LayoutRefreshController.PerformanceCounters()
        mediaTime = 1.1
        XCTAssertFalse(rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.1))

        XCTAssertTrue(rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.12))

        XCTAssertNotNil(rig.swipe.flight)
        XCTAssertEqual(rig.swipe.flight?.chained, true)
        XCTAssertTrue(refresh.layoutState.displayLinksByDisplay[displayId] === link)
        XCTAssertEqual(refresh.performanceCounters?.displayLinksInvalidated, 0)
        rig.swipe.cancelAll(reason: "test-complete")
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

    func testMonotonicLastPresentTimeAdvancesAcrossTicksAndUpdates() throws {
        var mediaTime = 1.06
        let rig = try makeRig(thirdWorkspace: true) { mediaTime }
        _ = try forwardSwipe(rig)
        mediaTime = 1.1
        XCTAssertFalse(rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.1))
        XCTAssertTrue(rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.12))
        let second = try XCTUnwrap(rig.swipe.flight)
        XCTAssertEqual(second.lastPresentTime, 1.1)

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 1.132)
        let afterTick = second.carried
        XCTAssertEqual(second.lastPresentTime, 1.132)
        XCTAssertNotEqual(afterTick, .zero)

        mediaTime = 1.12
        XCTAssertTrue(rig.swipe.update(cumulative: -40, timestamp: 1.125))
        XCTAssertEqual(second.lastPresentTime, 1.132)
        XCTAssertEqual(second.carried, afterTick)

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 1.148)
        XCTAssertEqual(second.lastPresentTime, 1.148)
        XCTAssertNotEqual(second.carried, afterTick)
    }

    func testChainFallbackRespectsPendingRevealGuardBeforeDroppingPreview() throws {
        var mediaTime = 1.06
        let rig = try makeRig(thirdWorkspace: true) { mediaTime }
        let third = try XCTUnwrap(rig.third)
        let blockedToken = WindowToken(pid: 985_521, windowId: 985_522)
        _ = WindowAdmissionTestSupport.track(blockedToken, in: third, controller: rig.controller)
        rig.manager.setLayoutReason(.nativeFullscreen, for: blockedToken)

        let second = try XCTUnwrap(rig.manager.workspaceId(named: "2"))
        let first = try forwardSwipe(rig)
        XCTAssertEqual(first.destination.id, second)
        mediaTime = 1.1
        XCTAssertFalse(rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1.1))
        XCTAssertTrue(rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.12))

        let destToken = WindowToken(pid: 985_523, windowId: 985_524)
        let axRef = AXWindowRef(element: AXUIElementCreateApplication(destToken.pid), windowId: destToken.windowId)
        let entry = WindowState(
            token: destToken,
            axRef: axRef,
            workspaceId: second,
            mode: .floating,
            managedReplacementMetadata: nil,
            ruleEffects: .none,
            admissionHints: .none
        )
        let targetFrame = CGRect(x: 40, y: 50, width: 600, height: 400)
        let transaction = try XCTUnwrap(rig.controller.layoutRefreshController.beginPendingRevealTransaction(
            for: entry,
            hiddenState: HiddenState(
                proportionalPosition: .zero,
                referenceMonitorId: rig.monitor.id,
                reason: .scratchpad
            ),
            targetFrame: targetFrame,
            monitor: rig.monitor
        ))
        let settlement = AXFrameSettlement(tokens: [destToken])
        first.settlement = settlement
        rig.controller.axManager.workspaceFrameSettlements = [settlement]
        settlement.reject(.init(pid: destToken.pid, window: axRef, frame: targetFrame))
        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 3)
        XCTAssertTrue(first.motionFinished)
        rig.swipe.didSubmitPlacement(first)
        rig.swipe.checkSettlement()

        XCTAssertTrue(rig.swipe.flights[rig.monitor.id] === first)
        XCTAssertTrue(rig.isPreviewVisible)

        XCTAssertNotNil(rig.controller.layoutRefreshController.takePendingRevealTransaction(
            for: destToken.windowId,
            matching: transaction
        ))
        rig.swipe.checkSettlement()

        XCTAssertFalse(rig.swipe.hasPresentation)
        XCTAssertFalse(rig.isPreviewVisible)
    }

    func testCommitStallsLeaveTheRenderServerSpringOnItsOriginalClock() throws {
        let rig = try makeRig { 10 }
        let destination = try XCTUnwrap(rig.manager.workspaceId(named: "2"))
        XCTAssertTrue(rig.swipe.animateSwitch(to: destination, on: rig.monitor.id, isNext: true))
        let flight = try XCTUnwrap(rig.swipe.flights[rig.monitor.id])
        let renderer = try XCTUnwrap(flight.renderer)
        let layer = try XCTUnwrap(rig.swipe.previews[rig.monitor.id]?.sourceLayer)
        let spring = try XCTUnwrap(renderer.makeAnimations().first)
        let target = layer.affineTransform()
        XCTAssertEqual(spring.beginTime, 10 + Self.frame)
        XCTAssertEqual(try XCTUnwrap(flight.timing?.flushedAt), 10)
        XCTAssertEqual(try XCTUnwrap(flight.timing?.commitStartedAt), 10)

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 10.2, frameInterval: Self.frame)
        XCTAssertEqual(flight.progress, flight.motion.progress(at: 10.2), accuracy: 1e-6)
        XCTAssertEqual(layer.affineTransform(), target)
        XCTAssertEqual(flight.renderer?.makeAnimations().first?.beginTime, spring.beginTime)

        rig.swipe.didSubmitPlacement(flight)
        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 12, frameInterval: Self.frame)
        XCTAssertFalse(rig.swipe.hasPresentation)
    }

    func testReleaseAfterARestingFingerAdvancesFromTheReleaseTime() throws {
        var mediaTime = 1.05
        let rig = try makeRig { mediaTime }
        _ = rig.swipe.prepare(monitorId: rig.monitor.id, timestamp: 1)
        rig.swipe.begin(axis: .horizontal, cumulative: -20, timestamp: 1.01)
        rig.swipe.update(cumulative: -260, timestamp: 1.05)
        mediaTime = 1.2
        XCTAssertTrue(rig.swipe.release(timestamp: 1.2, allowFlick: true))
        let flight = try XCTUnwrap(rig.swipe.flight)
        XCTAssertTrue(flight.committing)
        let released = flight.progress

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 1.25, frameInterval: Self.frame)

        XCTAssertGreaterThan(flight.progress, released)
        XCTAssertEqual(flight.progress, flight.motion.progress(at: 1.25), accuracy: 1e-6)
    }

    func testPlacementAndHandoffShareOneDeadlineAfterTheLastSpring() throws {
        var mediaTime = 10.0
        let rig = try makeRig { mediaTime }
        let destination = try XCTUnwrap(rig.manager.workspaceId(named: "2"))
        XCTAssertTrue(rig.swipe.animateSwitch(to: destination, on: rig.monitor.id, isNext: true))
        let flight = try XCTUnwrap(rig.swipe.flights[rig.monitor.id])
        let end = try XCTUnwrap(flight.renderer?.endTime)
        mediaTime = end
        XCTAssertEqual(rig.swipe.revealDelay(for: flight), .milliseconds(250))
        mediaTime += 0.2
        let remaining = try XCTUnwrap(rig.swipe.revealDelay(for: flight))
        XCTAssertGreaterThan(remaining, .milliseconds(49))
        XCTAssertLessThan(remaining, .milliseconds(51))
        mediaTime += 0.2
        XCTAssertEqual(rig.swipe.revealDelay(for: flight), .zero)
    }

    func testCommitStallKeepsAChainedSlideContinuous() throws {
        var mediaTime = 10.0
        let rig = try makeRig(thirdWorkspace: true) { mediaTime }
        let second = try XCTUnwrap(rig.manager.workspaceId(named: "2"))
        let third = try XCTUnwrap(rig.third)
        XCTAssertTrue(rig.swipe.animateSwitch(to: second, on: rig.monitor.id, isNext: true))
        let first = try XCTUnwrap(rig.swipe.flights[rig.monitor.id])
        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 10.05, frameInterval: Self.frame)
        let shown = first.offset(destination: true)
        mediaTime = 10.05

        XCTAssertTrue(rig.swipe.animateSwitch(to: third, on: rig.monitor.id, isNext: true))
        let chained = try XCTUnwrap(rig.swipe.flights[rig.monitor.id])
        XCTAssertFalse(chained === first)
        XCTAssertEqual(chained.offset(destination: false).dx, shown.dx, accuracy: 1e-6)
        XCTAssertEqual(chained.offset(destination: false).dy, shown.dy, accuracy: 1e-6)

        rig.swipe.tick(displayId: rig.monitor.displayId, timestamp: 10.15, frameInterval: Self.frame)
        let residual = try XCTUnwrap(first.residual(at: 10.15))
        XCTAssertNotEqual(residual, .zero)
        XCTAssertEqual(chained.carried.dx, residual.dx, accuracy: 1e-6)
        XCTAssertEqual(chained.carried.dy, residual.dy, accuracy: 1e-6)
    }

    private static let frame = 1.0 / 120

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
            hasNotch: false, name: "Swipe chaining smoothness test"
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
                ownedWindowRegistry: controller.ownedWindowRegistry,
                backdrop: backdrop,
                hasCaptureAccess: { true },
                captureDisplay: { _, _ in nil }
            ),
            previewFactory: { controller in
                WorkspaceSwipePreview(
                    ownedWindowRegistry: controller.ownedWindowRegistry,
                    backdrop: backdrop,
                    hasCaptureAccess: { true },
                    captureDisplay: { _, _ in nil }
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

private final class ChainingDisplayLinkSink: NSObject {
    @objc func fire(_: CADisplayLink) {}
}
