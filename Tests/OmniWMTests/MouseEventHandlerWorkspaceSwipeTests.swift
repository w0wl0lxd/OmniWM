// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class MouseEventHandlerWorkspaceSwipeTests: XCTestCase {
    @MainActor
    private struct Fixture {
        let controller: WMController
        let swipe: WorkspaceSwipePresentation
        let monitor: Monitor
        let source: WorkspaceDescriptor.ID
        let destination: WorkspaceDescriptor.ID

        var handler: MouseEventHandler {
            controller.mouseEventHandler
        }

        var activeWorkspace: WorkspaceDescriptor.ID? {
            controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id
        }
    }

    func testFlightCancelledMidGestureStillSwitchesOnceOnceTravelPassesTheTrigger() throws {
        let fixture = try makeFixture(fingers: 4)
        fixture.controller.settings.slideWorkspaceSwitches = true
        send(fixture, .began, fingers: 4, y: 0.2, at: 1)
        send(fixture, .changed, fingers: 4, y: 0.24, at: 1.01)
        XCTAssertNotNil(fixture.swipe.flight)
        XCTAssertTrue(fixture.handler.state.workspaceSwipePresented)
        XCTAssertFalse(fixture.handler.state.workspaceSwipeFired)

        fixture.swipe.handleInvalidation(workspaceId: fixture.source, domains: .layoutCommit)
        XCTAssertNil(fixture.swipe.flight)

        send(fixture, .changed, fingers: 4, y: 0.36, at: 1.02)
        XCTAssertFalse(fixture.handler.state.workspaceSwipePresented)
        XCTAssertEqual(fixture.activeWorkspace, fixture.source, "80 units is below the trigger")
        send(fixture, .changed, fingers: 4, y: 0.5, at: 1.03)
        XCTAssertEqual(fixture.activeWorkspace, fixture.destination)
        let slide = try XCTUnwrap(fixture.swipe.flights[fixture.monitor.id])
        XCTAssertEqual(slide.destination.id, fixture.destination)
        XCTAssertEqual(slide.visualSign, 1)
        XCTAssertNotNil(slide.renderer)
        send(fixture, .changed, fingers: 4, y: 0.6, at: 1.04)
        send(fixture, .ended, fingers: 0, y: 0, at: 1.05)
        XCTAssertEqual(fixture.activeWorkspace, fixture.destination, "The gesture must switch exactly once")
        XCTAssertTrue(fixture.swipe.flights[fixture.monitor.id] === slide)
        fixture.swipe.cancelAll(reason: "test")
    }

    func testFlightCancelledMidGestureStillSwitchesOnFlickRelease() throws {
        let fixture = try makeFixture(fingers: 4)
        fixture.controller.settings.slideWorkspaceSwitches = false
        send(fixture, .began, fingers: 4, y: 0.2, at: 1)
        send(fixture, .changed, fingers: 4, y: 0.24, at: 1.008)
        XCTAssertNotNil(fixture.swipe.flight)

        fixture.swipe.handleInvalidation(workspaceId: fixture.source, domains: .layoutCommit)
        send(fixture, .changed, fingers: 4, y: 0.26, at: 1.016)
        XCTAssertEqual(fixture.activeWorkspace, fixture.source)
        send(fixture, .ended, fingers: 0, y: 0, at: 1.024)

        XCTAssertEqual(fixture.activeWorkspace, fixture.destination)
        XCTAssertFalse(fixture.swipe.hasPresentation)
    }

    func testFifthTouchWithinGraceKeepsTheFlightAndRecoversWhenItLifts() throws {
        let fixture = try makeFixture(fingers: 4)
        send(fixture, .began, fingers: 4, y: 0.2, at: 1)
        send(fixture, .changed, fingers: 4, y: 0.24, at: 1.01)
        let flight = try XCTUnwrap(fixture.swipe.flight)

        send(fixture, .changed, fingers: 5, y: 0.25, at: 1.02)
        XCTAssertTrue(fixture.swipe.flight === flight)
        XCTAssertNil(flight.motion.target)
        XCTAssertEqual(fixture.handler.tapInputs.gesturePhase, .committed)

        send(fixture, .changed, fingers: 4, y: 0.28, at: 1.05)
        XCTAssertNil(fixture.handler.state.gestureFingerCountMismatchSince)
        XCTAssertTrue(fixture.swipe.flight === flight)
        XCTAssertNil(flight.motion.target)
        XCTAssertEqual(fixture.handler.tapInputs.gesturePhase, .committed)
        fixture.swipe.cancel(reason: "test-complete")
    }

    func testFifthTouchPastGraceSettlesTheFlightInsteadOfCancellingIt() throws {
        let fixture = try makeFixture(fingers: 4)
        send(fixture, .began, fingers: 4, y: 0.2, at: 1)
        send(fixture, .changed, fingers: 4, y: 0.24, at: 1.01)
        send(fixture, .changed, fingers: 4, y: 0.26, at: 1.02)
        let flight = try XCTUnwrap(fixture.swipe.flight)

        let grace = TrackpadGestureMode.workspaceSwitch(axis: .vertical).fingerCountGrace
        send(fixture, .changed, fingers: 5, y: 0.26, at: 1.03)
        XCTAssertTrue(fixture.swipe.flight === flight)
        send(fixture, .changed, fingers: 5, y: 0.26, at: 1.03 + grace + 0.01)

        XCTAssertTrue(fixture.swipe.flight === flight, "The flight must spring to rest, not vanish")
        XCTAssertNotNil(flight.motion.target)
        XCTAssertEqual(fixture.handler.tapInputs.gesturePhase, .idle)
        XCTAssertTrue(fixture.handler.state.suppressGestureStartUntilAllTouchesLift)
        XCTAssertEqual(fixture.activeWorkspace, fixture.source)
        fixture.swipe.cancel(reason: "test-complete")
    }

    func testWorkspaceSwipeTravelCorrectsOnlyTheVerticalAxisForSurfaceAspect() throws {
        let fixture = try makeFixture(fingers: 3)
        fixture.controller.settings.gestures.workspaceSwipeSensitivity = 1.5
        fixture.handler.state.gestureSurfaceAspectRatio = 0.63

        let handler = fixture.handler
        XCTAssertEqual(handler.workspaceSwipeTravel(.vertical, x: 7, y: 100), 100 * 0.63 * 1.5, accuracy: 0.0001)
        XCTAssertEqual(handler.workspaceSwipeTravel(.horizontal, x: 100, y: 7), 150, accuracy: 0.0001)
        XCTAssertEqual(handler.workspaceSwipeAxisUnits(.vertical, x: 7, y: 100), 63, accuracy: 0.0001)
    }

    func testVerticalFlightProgressFollowsSurfaceAspect() throws {
        func progress(aspect: CGFloat) throws -> Double {
            let fixture = try makeFixture(fingers: 3)
            let heights = [0.2] + (3 ... 12).map { 0.2 + 0.02 * Double($0) }
            for (index, height) in heights.enumerated() {
                send(
                    fixture, index == 0 ? .began : .changed, fingers: 3, y: height,
                    at: 1 + 0.05 * Double(index), aspect: aspect
                )
            }
            let flight = try XCTUnwrap(fixture.swipe.flight)
            let value = flight.progress
            fixture.swipe.cancel(reason: "test-complete")
            return value
        }

        let square = try progress(aspect: 1)
        let wide = try progress(aspect: 0.5)
        XCTAssertGreaterThan(square, 0)
        XCTAssertEqual(wide, square * 0.5, accuracy: 0.001)
    }

    func testReleaseFallbackAppliesSensitivityToReleaseVelocity() throws {
        XCTAssertFalse(try releaseFallbackFires(sensitivity: 0.5, aspect: 1))
        XCTAssertTrue(try releaseFallbackFires(sensitivity: 2, aspect: 1))
    }

    func testReleaseFallbackVelocityFollowsSurfaceAspect() throws {
        XCTAssertFalse(try releaseFallbackFires(sensitivity: 0.5, aspect: 1), "250 u/s is below the release threshold")
        XCTAssertTrue(try releaseFallbackFires(sensitivity: 0.5, aspect: 2), "Aspect scaling lifts it to 500 u/s")
    }

    private func releaseFallbackFires(sensitivity: Double, aspect: CGFloat) throws -> Bool {
        let fixture = try makeFixture(fingers: 3)
        fixture.controller.settings.gestures.workspaceSwipeSensitivity = sensitivity
        fixture.controller.motionPolicy.animationsEnabled = false
        send(fixture, .began, fingers: 3, y: 0.2, at: 1, aspect: aspect)
        send(fixture, .changed, fingers: 3, y: 0.22, at: 1.02, aspect: aspect)
        send(fixture, .changed, fingers: 3, y: 0.24, at: 1.04, aspect: aspect)
        send(fixture, .ended, fingers: 0, y: 0, at: 1.05, aspect: aspect)
        return fixture.activeWorkspace == fixture.destination
    }

    private func send(
        _ fixture: Fixture,
        _ phase: NSEvent.Phase,
        fingers: Int,
        y: CGFloat,
        at timestamp: TimeInterval,
        aspect: CGFloat = 1
    ) {
        let touch = MouseEventHandler.GestureTouchSample(phase: .moved, normalizedPosition: CGPoint(x: 0.5, y: y))
        var snapshot = MouseEventHandler.GestureEventSnapshot(
            location: CGPoint(x: 800, y: 450),
            phaseRawValue: phase.rawValue,
            timestamp: timestamp,
            touches: phase == .ended || phase == .cancelled ? [] : Array(repeating: touch, count: fingers)
        )
        snapshot.surfaceAspectRatio = aspect
        fixture.handler.receiveTapGestureEvent(snapshot)
    }

    private func makeFixture(fingers: Int) throws -> Fixture {
        let controller = WMController(settings: makeSettings(), windowFocusOperations: WindowFocusOperations(
            activateApp: { _ in }, focusSpecificWindow: { _, _, _ in }, raiseWindow: { _ in }
        ))
        controller.motionPolicy.animationsEnabled = true
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let monitor = Monitor(
            id: .init(displayId: 1), displayId: 1, frame: frame, visibleFrame: frame,
            hasNotch: false, name: "Swipe input test"
        )
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        let source = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        let destination = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
        let third = try XCTUnwrap(manager.workspaceId(for: "3", createIfMissing: true))
        manager.assignWorkspaceToMonitor(third, monitorId: monitor.id)
        XCTAssertTrue(manager.setActiveWorkspace(source, on: monitor.id))
        let backdrop = try makeBackdrop()
        let swipe = WorkspaceSwipePresentation(
            refreshController: controller.layoutRefreshController,
            previewSurface: WorkspaceSwipePreview(
                ownedWindowRegistry: controller.ownedWindowRegistry,
                backdrop: backdrop, hasCaptureAccess: { true }
            ),
            previewFactory: { controller in
                WorkspaceSwipePreview(
                    ownedWindowRegistry: controller.ownedWindowRegistry, backdrop: backdrop, hasCaptureAccess: { true }
                )
            },
            mediaTimeProvider: { 1.4 }
        )
        controller.layoutRefreshController.workspaceSwipe = swipe
        controller.settings.gestures.scrollEnabled = false
        controller.settings.gestures.workspaceSwipeEnabled = true
        controller.settings.gestures.workspaceSwipeAxis = .vertical
        controller.settings.gestures.workspaceSwipeFingerCount = fingers == 4 ? .four : .three
        addTeardownBlock { @MainActor in swipe.cancel(reason: "test") }
        return Fixture(controller: controller, swipe: swipe, monitor: monitor, source: source, destination: destination)
    }

    private func makeSettings() -> SettingsStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MouseEventHandlerWorkspaceSwipeTests-\(UUID().uuidString)", isDirectory: true)
        return SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
    }

    private func makeBackdrop() throws -> WorkspaceSwipeBackdrop {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1600, height: 900, bitsPerComponent: 8, bytesPerRow: 1600 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        let wallpaper = OverviewWallpaperCache()
        wallpaper.desktopImageURL = { _ in nil }
        wallpaper.captureWallpaper = { _ in image }
        return WorkspaceSwipeBackdrop(wallpaperCache: wallpaper)
    }
}
