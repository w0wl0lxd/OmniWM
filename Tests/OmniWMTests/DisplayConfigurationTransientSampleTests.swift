// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class DisplayConfigurationTransientSampleTests: XCTestCase {
    private var sampledMonitors: [Monitor] = []

    func testMenuBarTransitionsReconcileOnlyTheStaleTopEdge() {
        let screen = CGRect(x: 1440, y: 900, width: 1680, height: 1050)
        let bounds = CGRect(x: 1440, y: -1050, width: 1680, height: 1050)
        let hidden = CGRect(x: 1480, y: 934, width: 1640, height: 1016)
        let shown = CGRect(x: 1480, y: 934, width: 1640, height: 986)
        func window(_ owner: String, _ frame: CGRect) -> [String: Any] {
            [
                kCGWindowOwnerName as String: owner,
                kCGWindowLayer as String: CGWindowLevelForKey(.mainMenuWindow),
                kCGWindowBounds as String: frame.dictionaryRepresentation
            ]
        }
        let menu = CGRect(origin: bounds.origin, size: CGSize(width: bounds.width, height: 30))
        let overlay = window("Overlay", CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 35))
        let otherDisplay = window("Window Server", menu.offsetBy(dx: -bounds.minX, dy: -bounds.minY))
        var restoring = MenuBarInsetSample(autoHides: false) {
            [overlay, otherDisplay, window("Window Server", menu)]
        }
        var hiding = MenuBarInsetSample(autoHides: true) {
            [window("Window Server", menu.offsetBy(dx: 0, dy: -menu.height))]
        }
        XCTAssertEqual(restoring.visibleFrame(hidden, screen: screen, safeAreaTop: 0, displayBounds: bounds), shown)
        XCTAssertEqual(hiding.visibleFrame(shown, screen: screen, safeAreaTop: 0, displayBounds: bounds), hidden)
        XCTAssertEqual(hiding.visibleFrame(shown, screen: screen, safeAreaTop: 30, displayBounds: bounds), shown)
        let reserved = shown.insetBy(dx: 0, dy: 5)
        XCTAssertEqual(hiding.visibleFrame(reserved, screen: screen, safeAreaTop: 0, displayBounds: bounds), reserved)

        var missing = MenuBarInsetSample(autoHides: false) {
            [overlay, otherDisplay, window("Window Server", menu.offsetBy(dx: 0, dy: -menu.height))]
        }
        XCTAssertEqual(missing.visibleFrame(hidden, screen: screen, safeAreaTop: 0, displayBounds: bounds), hidden)
    }

    func testMissingOrUnrelatedWindowDataKeepsTheReportedFrame() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let bar = CGRect(origin: screen.origin, size: CGSize(width: screen.width, height: 30))
        let window: [String: Any] = [
            kCGWindowOwnerName as String: "Window Server",
            kCGWindowLayer as String: CGWindowLevelForKey(.normalWindow),
            kCGWindowBounds as String: bar.dictionaryRepresentation
        ]
        var menu = window
        menu[kCGWindowLayer as String] = Int64(CGWindowLevelForKey(.mainMenuWindow))
        var malformed = menu
        malformed[kCGWindowBounds as String] = NSNull()
        var unrelated = MenuBarInsetSample(autoHides: false) { [window, malformed] }
        var missing = MenuBarInsetSample(autoHides: false) { nil }
        var matching = MenuBarInsetSample(autoHides: false) { [window, malformed, menu] }
        var expected = screen
        expected.size.height -= bar.height

        XCTAssertEqual(unrelated.visibleFrame(screen, screen: screen, safeAreaTop: 0, displayBounds: screen), screen)
        XCTAssertEqual(missing.visibleFrame(screen, screen: screen, safeAreaTop: 0, displayBounds: screen), screen)
        XCTAssertEqual(matching.visibleFrame(screen, screen: screen, safeAreaTop: 0, displayBounds: screen), expected)
    }

    func testWindowInventoryIsLazyAndSharedAcrossDisplaysInOneSample() {
        var reads = 0
        var sample = MenuBarInsetSample(autoHides: false) {
            reads += 1
            return []
        }
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 870)
        XCTAssertEqual(sample.visibleFrame(visible, screen: screen, safeAreaTop: 0, displayBounds: screen), visible)
        XCTAssertEqual(sample.visibleFrame(screen, screen: screen, safeAreaTop: 30, displayBounds: screen), screen)
        XCTAssertEqual(reads, 0)

        for display in [screen, screen.offsetBy(dx: screen.width, dy: 0)] {
            XCTAssertEqual(
                sample.visibleFrame(display, screen: display, safeAreaTop: 0, displayBounds: display),
                display
            )
        }
        XCTAssertEqual(reads, 1)
    }

    func testStartingObservationReconcilesMenuBarInsetThatSettledAfterServiceStart() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let withMenuBar = makeMonitor(displayId: 1, name: "External", originX: 0, width: 1440, menuBarHeight: 30)
        let withoutMenuBar = makeMonitor(displayId: 1, name: "External", originX: 0, width: 1440)
        let bar = controller.settings.workspaceBar
        bar.position = .left
        bar.fullWidth = true
        controller.settings.gaps.outerGapTop = 0
        controller.settings.borders.enabled = false

        lifecycle.monitorConfiguration.refreshForServiceStart(currentMonitors: [withMenuBar])
        XCTAssertEqual(controller.workspaceManager.monitors, [withMenuBar])
        lifecycle.monitorConfiguration.currentMonitorsProvider = { [withoutMenuBar] }
        controller.eventIntake.open(sink: controller.eventInterpreter)
        defer {
            lifecycle.monitorConfiguration.stopObserving()
            lifecycle.topologyInventory.cancel()
            controller.eventIntake.close()
            controller.layoutRefreshController.resetState()
        }

        lifecycle.monitorConfiguration.startObserving()
        controller.eventIntake.drainNow()

        let monitor = try XCTUnwrap(controller.workspaceManager.monitors.first)
        XCTAssertEqual(monitor.visibleFrame, withoutMenuBar.frame)
        let resolved = bar.resolved(for: monitor)
        let barFrame = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)
            .frame(fittingLength: 100, monitor: monitor, resolved: resolved)
        XCTAssertEqual(barFrame.height, withoutMenuBar.frame.height)
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 1).workingFrame.maxY, withoutMenuBar.frame.maxY)
    }

    func testTransientUnusableResampleDoesNotTearDownPresentMonitor() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let manager = controller.serviceLifecycleManager
        defer { controller.layoutRefreshController.resetState() }
        manager.topologyInventory.sampleProvider = { nil }
        manager.topologyInventory.sleeper = { _ in await Task.yield() }

        let first = makeMonitor(displayId: 1, name: "First", originX: 0, width: 1440)
        let second = makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1440)
        controller.workspaceManager.applyMonitorConfigurationChange([first, second])
        controller.niriLayoutHandler.enableNiriLayout()
        controller.syncMonitorsToNiriEngine()
        let niriSecond = try XCTUnwrap(controller.niriEngine?.monitor(for: second.id))
        let seq = controller.workspaceManager.worldSeq

        manager.monitorConfiguration.currentMonitorsProvider = { [
            first,
            self.makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1)
        ] }
        manager.monitorConfiguration.handle(.disconnected(second.id))

        XCTAssertTrue(controller.niriEngine?.monitor(for: second.id) === niriSecond)
        XCTAssertEqual(controller.workspaceManager.monitors, [first, second])
        XCTAssertEqual(controller.workspaceManager.worldSeq, seq)

        let moved = makeMonitor(displayId: 2, name: "Second", originX: 1540, width: 1440)
        manager.monitorConfiguration.currentMonitorsProvider = { [first, moved] }
        manager.monitorConfiguration.handle(.reconfigured(moved))

        XCTAssertEqual(controller.workspaceManager.monitors, [first, moved])
        XCTAssertNotNil(controller.niriEngine?.monitor(for: second.id))
        XCTAssertGreaterThan(controller.workspaceManager.worldSeq, seq)
    }

    func testObserverIgnoresUnusableSampleAsBaseline() {
        let first = makeMonitor(displayId: 1, name: "First", originX: 0, width: 1440)
        let second = makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1440)
        sampledMonitors = [first, second]
        let observer = DisplayConfigurationObserver(initialMonitors: sampledMonitors) { self.sampledMonitors }
        var events: [DisplayConfigurationObserver.DisplayEvent] = []
        var samplesWithoutChange = 0
        observer.setEventHandler { events.append($0) }
        observer.onSampleWithoutChange = { samplesWithoutChange += 1 }

        sampledMonitors = [makeMonitor(displayId: 1, name: "First", originX: 0, width: 1), second]
        observer.sampleNow()
        XCTAssertEqual(samplesWithoutChange, 0)
        sampledMonitors = [first, second]
        observer.sampleNow()

        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(samplesWithoutChange, 1)
    }

    func testObserverRetriesUnusableSampleAndEmitsChangeWhenMonitorsSettle() async {
        let first = makeMonitor(displayId: 1, name: "First", originX: 0, width: 1440)
        let second = makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1440)
        var attempts = 0
        let observer = DisplayConfigurationObserver(initialMonitors: [first]) {
            attempts += 1
            if attempts == 1 {
                return []
            }
            return [first, second]
        }
        observer.unusableSampleRetryInterval = 10_000_000
        observer.maxUnusableSampleRetries = 3

        let recovered = expectation(description: "Recovered after transient unusable sample")
        var changes: [DisplayConfigurationObserver.ConfigurationChange] = []
        observer.setConfigurationChangeHandler { change in
            changes.append(change)
            recovered.fulfill()
        }

        observer.sampleNow()
        await fulfillment(of: [recovered], timeout: failureBound)

        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes.first?.connected, [second])
        XCTAssertEqual(changes.first?.disconnected, [])
    }

    func testObserverEmitsSingleAtomicConfigurationChangeForMultipleDisconnects() {
        let first = makeMonitor(displayId: 1, name: "First", originX: 0, width: 1440)
        let second = makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1440)
        let third = makeMonitor(displayId: 3, name: "Third", originX: 2880, width: 1440)
        sampledMonitors = [first, second, third]
        let observer = DisplayConfigurationObserver(initialMonitors: sampledMonitors) { self.sampledMonitors }
        var batches: [DisplayConfigurationObserver.ConfigurationChange] = []
        observer.setConfigurationChangeHandler { batches.append($0) }

        sampledMonitors = [first]
        observer.sampleNow()

        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches.first?.disconnected, [second.id, third.id])
        XCTAssertEqual(batches.first?.connected, [])
    }

    func testApplyMonitorConfigurationChangedCleansUpUnannouncedRemovedMonitor() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "UnannouncedRemovedMonitor")
        let manager = controller.serviceLifecycleManager
        defer {
            manager.topologyInventory.cancel()
            controller.layoutRefreshController.resetState()
        }
        manager.topologyInventory.sampleProvider = { nil }
        manager.topologyInventory.sleeper = { _ in await Task.yield() }

        let first = makeMonitor(displayId: 1, name: "First", originX: 0, width: 1440)
        let second = makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1440)
        controller.workspaceManager.applyMonitorConfigurationChange([first, second])
        controller.niriLayoutHandler.enableNiriLayout()
        controller.syncMonitorsToNiriEngine()
        XCTAssertNotNil(controller.niriEngine?.monitor(for: second.id))

        let resizedFirst = makeMonitor(displayId: 1, name: "First", originX: 0, width: 1600)
        manager.monitorConfiguration.currentMonitorsProvider = { [resizedFirst] }
        manager.monitorConfiguration.handle(.reconfigured(resizedFirst))

        XCTAssertEqual(controller.workspaceManager.monitors, [resizedFirst])
        XCTAssertNil(controller.niriEngine?.monitor(for: second.id))
    }

    func testFallbackMonitorIDMatchesItsDisplayID() {
        let fallback = Monitor.fallback()
        XCTAssertEqual(fallback.id.displayId, fallback.displayId)
    }

    func testSafeApertureChangeResamplesNotchMetadata() async {
        let plain = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1512)
        let notched = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1512, notchRange: 666 ... 846)
        let external = makeMonitor(displayId: 2, name: "External", originX: 1512, width: 1440)
        sampledMonitors = [plain, external]
        let observer = DisplayConfigurationObserver(initialMonitors: sampledMonitors) { self.sampledMonitors }
        var reconfigured: [Monitor] = []
        var resampled: XCTestExpectation?
        observer.setEventHandler { event in
            guard case let .reconfigured(monitor) = event else {
                XCTFail("Unexpected display event \(event)")
                return
            }
            reconfigured.append(monitor)
            resampled?.fulfill()
        }

        for builtIn in [notched, plain] {
            sampledMonitors = [builtIn, external]
            let notified = expectation(description: "Resampled after safe aperture change")
            resampled = notified
            NotificationCenter.default.post(name: .screenSafeApertureDidChange, object: nil)
            await fulfillment(of: [notified], timeout: failureBound)
        }
        observer.sampleNow()

        XCTAssertEqual(reconfigured, [notched, plain])
    }

    func testObserverReportsMainDisplaySwapWithUnchangedGeometry() {
        sampledMonitors = [
            makeMonitor(displayId: 1, name: "First", originX: 0, width: 1440, isMain: true),
            makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1440, isMain: false)
        ]
        let observer = DisplayConfigurationObserver(initialMonitors: sampledMonitors) { self.sampledMonitors }
        var reconfigured: [Monitor] = []
        observer.setEventHandler { event in
            guard case let .reconfigured(monitor) = event else {
                XCTFail("Unexpected display event \(event)")
                return
            }
            reconfigured.append(monitor)
        }
        let swapped = [
            makeMonitor(displayId: 1, name: "First", originX: 0, width: 1440, isMain: false),
            makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1440, isMain: true)
        ]

        sampledMonitors = swapped
        observer.sampleNow()
        observer.sampleNow()

        XCTAssertEqual(reconfigured.sorted { $0.displayId < $1.displayId }, swapped)
    }

    func testUsableConfigurationRejectsNonFiniteAndEmptyVisibleFrames() {
        let valid = makeMonitor(displayId: 1, name: "Valid", originX: 0, width: 1440)
        let nanWidth = Monitor(
            id: .init(displayId: 2),
            displayId: 2,
            frame: CGRect(x: 0, y: 0, width: CGFloat.nan, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            hasNotch: false,
            name: "NaN"
        )
        let infOrigin = Monitor(
            id: .init(displayId: 3),
            displayId: 3,
            frame: CGRect(x: CGFloat.infinity, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            hasNotch: false,
            name: "Infinite"
        )
        let zeroVisible = Monitor(
            id: .init(displayId: 4),
            displayId: 4,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 0),
            hasNotch: false,
            name: "ZeroVisible"
        )

        XCTAssertTrue(Monitor.isUsableConfiguration([valid]))
        XCTAssertFalse(Monitor.isUsableConfiguration([valid, nanWidth]))
        XCTAssertFalse(Monitor.isUsableConfiguration([valid, infOrigin]))
        XCTAssertFalse(Monitor.isUsableConfiguration([valid, zeroVisible]))
    }

    func testPointerEdgeTopologyFlipYUsesZeroOriginPrimaryMonitorRatherThanTallerPortraitSecondary() {
        let portraitSecondary = Monitor(
            id: .init(displayId: 2),
            displayId: 2,
            frame: CGRect(x: 1728, y: 0, width: 640, height: 1280),
            visibleFrame: CGRect(x: 1728, y: 0, width: 640, height: 1280),
            hasNotch: false,
            name: "Portrait",
            isMain: false
        )
        let primary = Monitor(
            id: .init(displayId: 1),
            displayId: 1,
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1080),
            hasNotch: true,
            name: "Built-in",
            isMain: true
        )

        XCTAssertEqual(PointerEdgeTopology.flipY(for: [portraitSecondary, primary], fallback: 0), 1117)

        let controller = WindowAdmissionTestSupport.controller(prefix: "PointerEdgeFlipY")
        defer { controller.layoutRefreshController.resetState() }
        controller.settings.pointer.enabled = true
        controller.workspaceManager.applyMonitorConfigurationChange([portraitSecondary, primary])
        controller.publishPointerEdgeTopology()

        XCTAssertTrue(controller.pointerEdgeBarrier.currentTopology.isEnabled)
        XCTAssertEqual(controller.pointerEdgeBarrier.currentTopology.flipY, 1117)
    }

    func testDisplayConfigurationObserverAndHandlerInvalidateScreenCoordinateSpaceCache() {
        let first = makeMonitor(displayId: 1, name: "First", originX: 0, width: 1440)
        let second = makeMonitor(displayId: 2, name: "Second", originX: 1440, width: 1440)
        sampledMonitors = [first]
        let observer = DisplayConfigurationObserver(initialMonitors: sampledMonitors) { self.sampledMonitors }

        let beforeNotification = ScreenCoordinateSpace.cacheInvalidationCount
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertGreaterThan(ScreenCoordinateSpace.cacheInvalidationCount, beforeNotification)

        let beforeSampleNow = ScreenCoordinateSpace.cacheInvalidationCount
        observer.sampleNow()
        XCTAssertGreaterThan(ScreenCoordinateSpace.cacheInvalidationCount, beforeSampleNow)

        let controller = WindowAdmissionTestSupport.controller(prefix: "CoordinateCacheInvalidation")
        let handler = controller.serviceLifecycleManager.monitorConfiguration
        defer { controller.layoutRefreshController.resetState() }

        let beforeRefresh = ScreenCoordinateSpace.cacheInvalidationCount
        handler.refreshForServiceStart(currentMonitors: [first])
        XCTAssertGreaterThan(ScreenCoordinateSpace.cacheInvalidationCount, beforeRefresh)

        let beforeApply = ScreenCoordinateSpace.cacheInvalidationCount
        handler.applyMonitorConfigurationChanged(currentMonitors: [first, second], performPostUpdateActions: false)
        XCTAssertGreaterThan(ScreenCoordinateSpace.cacheInvalidationCount, beforeApply)
    }

    func testScreenCoordinateSpaceRefreshRetainsCachedFallbackForOffMainQueriesAfterInvalidation() async {
        ScreenCoordinateSpace.refreshCache()
        let before = ScreenCoordinateSpace.cacheInvalidationCount
        ScreenCoordinateSpace.invalidateCache()
        XCTAssertEqual(ScreenCoordinateSpace.cacheInvalidationCount, before + 1)

        let offMainPoint = await Task.detached {
            ScreenCoordinateSpace.toAppKit(point: CGPoint(x: 100, y: 100))
        }.value
        XCTAssertTrue(offMainPoint.x.isFinite && offMainPoint.y.isFinite)

        let offMainFlipY = await Task.detached {
            ScreenCoordinateSpace.primaryFlipY
        }.value
        XCTAssertTrue(offMainFlipY.isFinite)
    }

    func testRejectedUnusableDrainSyncsObserverBaselineAndRetriesRecovery() async {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let initial = makeMonitor(displayId: 1, name: "Primary", originX: 0, width: 1440)
        let resized = makeMonitor(displayId: 1, name: "Primary", originX: 0, width: 1920)
        let unusable = makeMonitor(displayId: 1, name: "Primary", originX: 0, width: 1)
        var retrySampled: XCTestExpectation?

        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        sampledMonitors = [resized]
        lifecycle.monitorConfiguration.currentMonitorsProvider = {
            retrySampled?.fulfill()
            retrySampled = nil
            return self.sampledMonitors
        }
        parkTopologyInventory(of: controller)
        controller.eventIntake.open(sink: controller.eventInterpreter)
        defer {
            lifecycle.monitorConfiguration.stopObserving()
            controller.eventIntake.close()
            lifecycle.topologyInventory.cancel()
            controller.layoutRefreshController.resetState()
        }

        // The observer accepts the resized display, but the display is unusable when the change is applied.
        lifecycle.monitorConfiguration.startObserving()
        sampledMonitors = [unusable]
        controller.eventIntake.drainNow()
        XCTAssertEqual(controller.workspaceManager.monitors, [initial])

        sampledMonitors = [resized]
        let recovered = expectation(description: "Observer resampled after the rejected change")
        retrySampled = recovered
        await fulfillment(of: [recovered], timeout: failureBound)
        controller.eventIntake.drainNow()

        XCTAssertEqual(controller.workspaceManager.monitors, [resized])
    }

    func testSystemWakeReconcilesMonitorConfigurationChangedWhileAsleep() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let initial = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1440)
        let updated = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 2048)

        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        sampledMonitors = [initial]
        lifecycle.monitorConfiguration.currentMonitorsProvider = { self.sampledMonitors }
        parkTopologyInventory(of: controller)
        controller.eventIntake.open(sink: controller.eventInterpreter)
        defer {
            lifecycle.monitorConfiguration.stopObserving()
            controller.eventIntake.close()
            lifecycle.topologyInventory.cancel()
            controller.layoutRefreshController.resetState()
        }

        lifecycle.monitorConfiguration.startObserving()
        controller.eventIntake.drainNow()
        XCTAssertEqual(controller.workspaceManager.monitors, [initial])

        sampledMonitors = [updated]
        lifecycle.handleSystemWake()
        controller.eventIntake.drainNow()

        XCTAssertEqual(controller.workspaceManager.monitors, [updated])
    }

    func testSleepAndLockSuspendNativeFullscreenTimeoutsUntilWakeAndUnlock() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let workspaceManager = controller.workspaceManager
        let monitor = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1440)
        workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id)
        let token = WindowToken(pid: 88_102, windowId: 88_202)
        _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        parkTopologyInventory(of: controller)
        defer {
            _ = workspaceManager.restoreNativeFullscreenRecord(for: token)
            lifecycle.topologyInventory.cancel()
            controller.layoutRefreshController.resetState()
            controller.isLockScreenActive = false
        }
        XCTAssertTrue(workspaceManager.requestNativeFullscreenEnter(token, in: workspaceId))
        XCTAssertEqual(workspaceManager.nativeFullscreenTransitionTimeoutCount, 1)

        controller.eventInterpreter.handleIntakeEvent(StampedIntakeEvent(seq: 1, event: .systemSleep))
        XCTAssertEqual(workspaceManager.nativeFullscreenTransitionTimeoutCount, 0)

        lifecycle.handleSystemWake()
        XCTAssertEqual(workspaceManager.nativeFullscreenTransitionTimeoutCount, 1)

        controller.isLockScreenActive = true
        XCTAssertEqual(workspaceManager.nativeFullscreenTransitionTimeoutCount, 0)

        controller.isLockScreenActive = false
        lifecycle.handleUnlockDetected()
        XCTAssertEqual(workspaceManager.nativeFullscreenTransitionTimeoutCount, 1)
    }

    func testDisplayReconfigurationInvalidatesNiriPrimarySpansAndRequestsRelayoutForActiveWorkspaces() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let refreshController = controller.layoutRefreshController
        let initial = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1440)
        let resized = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1920)

        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        controller.niriLayoutHandler.enableNiriLayout()
        let workspaceId = try XCTUnwrap(controller.workspaceManager.activeWorkspaceOrFirst(on: initial.id)?.id)
        let engine = try XCTUnwrap(controller.niriEngine)
        let column = NiriContainer()
        column.width = .proportion(0.5)
        column.cachedWidth = 720
        column.cachedHeight = 450
        engine.ensureRoot(for: workspaceId).appendChild(column)
        parkTopologyInventory(of: controller)
        refreshController.resetState()
        controller.isLockScreenActive = true
        defer {
            lifecycle.topologyInventory.cancel()
            refreshController.resetState()
            controller.isLockScreenActive = false
        }
        XCTAssertNil(refreshController.layoutState.pendingRefresh)

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(currentMonitors: [resized])

        XCTAssertEqual(column.cachedWidth, 0)
        XCTAssertEqual(column.cachedHeight, 0)
        let pending = try XCTUnwrap(refreshController.layoutState.pendingRefresh)
        XCTAssertEqual(pending.kind, .relayout)
        XCTAssertEqual(pending.reason, .monitorSettingsChanged)
        XCTAssertTrue(pending.affectedWorkspaceIds.isEmpty)
    }

    func testDisplayReconfigurationSuppressesStalePlaceholderDisplayContextUntilFreshProjection() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let placeholders = controller.nativeFullscreenPlaceholderManager
        let initial = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1440)
        let resized = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1920)
        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        let staleUpdate = try makePlaceholderUpdate(on: initial, controller: controller)
        parkTopologyInventory(of: controller)
        defer {
            controller.serviceLifecycleManager.topologyInventory.cancel()
            placeholders.removeAll()
            controller.layoutRefreshController.resetState()
        }

        placeholders.apply([staleUpdate])
        XCTAssertEqual(placeholders.diagnosticsSnapshot().first?.appliedVisible, true)

        controller.serviceLifecycleManager.monitorConfiguration
            .applyMonitorConfigurationChanged(currentMonitors: [resized])
        placeholders.setTopologyStabilityRevealSuppressed(false)
        XCTAssertEqual(placeholders.diagnosticsSnapshot().first?.appliedVisible, false)

        placeholders.apply([staleUpdate])
        XCTAssertEqual(placeholders.diagnosticsSnapshot().first?.appliedVisible, false)

        // The surface reconciler reports a frame-only change of a known placeholder as a move.
        try placeholders.moveForAnimation(makePlaceholderUpdate(on: resized, controller: controller))
        XCTAssertEqual(placeholders.diagnosticsSnapshot().first?.appliedVisible, true)
    }

    func testNativeFullscreenPlaceholderClearsStaleSuppressionWhenDisplayReturnsToOriginalGeometry() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let placeholders = controller.nativeFullscreenPlaceholderManager
        let initial = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1512)
        let intermediate = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1728)
        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        let initialUpdate = try makePlaceholderUpdate(on: initial, controller: controller)
        parkTopologyInventory(of: controller)
        defer {
            lifecycle.topologyInventory.cancel()
            placeholders.removeAll()
            controller.layoutRefreshController.resetState()
        }

        placeholders.apply([initialUpdate])
        XCTAssertEqual(placeholders.diagnosticsSnapshot().first?.appliedVisible, true)

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(currentMonitors: [intermediate])
        XCTAssertEqual(placeholders.diagnosticsSnapshot().first?.appliedVisible, false)

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(currentMonitors: [initial])
        placeholders.setTopologyStabilityRevealSuppressed(false)

        XCTAssertEqual(placeholders.diagnosticsSnapshot().first?.appliedVisible, true)
    }

    // Keeps the topology inventory waiting so that it never reaches its full-rescan fallback.
    private func parkTopologyInventory(of controller: WMController) {
        let inventory = controller.serviceLifecycleManager.topologyInventory
        inventory.sampleProvider = { nil }
        inventory.sleeper = { _ in try await Task.sleep(for: .seconds(60)) }
    }

    private func makePlaceholderUpdate(
        on monitor: Monitor,
        controller: WMController
    ) throws -> NativeFullscreenPlaceholderUpdate {
        let token = WindowToken(pid: 88_101, windowId: 88_201)
        let scale = controller.backingScaleFactor(for: monitor)
        return try NativeFullscreenPlaceholderUpdate(
            originalToken: token,
            currentToken: token,
            workspaceId: XCTUnwrap(controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id),
            windowTitle: "Doc",
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            displayContext: NativeFullscreenDisplayContext(
                workingFrame: controller.layoutFrames(for: monitor, scale: scale).workingFrame,
                scale: scale
            ),
            selected: false,
            visible: true
        )
    }

    private func makeMonitor(
        displayId: CGDirectDisplayID,
        name: String,
        originX: CGFloat,
        width: CGFloat,
        notchRange: ClosedRange<CGFloat>? = nil,
        isMain: Bool? = nil,
        menuBarHeight: CGFloat = 0
    ) -> Monitor {
        let frame = CGRect(x: originX, y: 0, width: width, height: 900)
        return Monitor(
            id: .init(displayId: displayId),
            displayId: displayId,
            frame: frame,
            visibleFrame: CGRect(x: originX, y: 0, width: width, height: frame.height - menuBarHeight),
            hasNotch: notchRange != nil,
            notchRange: notchRange,
            name: name,
            isMain: isMain
        )
    }
}
