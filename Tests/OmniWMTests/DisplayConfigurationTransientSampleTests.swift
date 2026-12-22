// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class DisplayConfigurationTransientSampleTests: XCTestCase {
    private var sampledMonitors: [Monitor] = []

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
        observer.setEventHandler { events.append($0) }

        sampledMonitors = [makeMonitor(displayId: 1, name: "First", originX: 0, width: 1), second]
        observer.sampleNow()
        sampledMonitors = [first, second]
        observer.sampleNow()

        XCTAssertTrue(events.isEmpty)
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

    func testObserverRetriesUnusableSampleUntilConfigurationRecovers() async throws {
        let initial = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1440)
        let resized = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1728)
        let unusable = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1)
        sampledMonitors = [unusable]

        let observer = DisplayConfigurationObserver(initialMonitors: [initial]) { self.sampledMonitors }
        defer { observer.stop() }
        var retryCount = 0
        let reconfigured = expectation(description: "Recovered monitor reconfigured")
        var observed: [Monitor] = []
        observer.setEventHandler { event in
            if case let .reconfigured(monitor) = event {
                observed.append(monitor)
                reconfigured.fulfill()
            }
        }
        observer.setRetrySleeperForTests { _ in
            retryCount += 1
            if retryCount == 2 {
                self.sampledMonitors = [resized]
            }
            await Task.yield()
        }

        observer.sampleNow()
        XCTAssertTrue(observer.isRetryPendingForTests)
        await fulfillment(of: [reconfigured], timeout: failureBound)

        XCTAssertEqual(retryCount, 2)
        XCTAssertEqual(observed, [resized])
        XCTAssertFalse(observer.isRetryPendingForTests)
    }

    func testRejectedUnusableDrainSyncsObserverBaselineAndRetriesRecovery() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let initial = makeMonitor(displayId: 1, name: "Primary", originX: 0, width: 1440)
        let resized = makeMonitor(displayId: 1, name: "Primary", originX: 0, width: 1920)
        let unusable = makeMonitor(displayId: 1, name: "Primary", originX: 0, width: 1)

        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        sampledMonitors = [resized]
        lifecycle.monitorConfiguration.currentMonitorsProvider = { self.sampledMonitors }
        controller.eventIntake.open(sink: controller.eventInterpreter)
        lifecycle.topologyInventory.sampleProvider = { nil }
        lifecycle.topologyInventory.sleeper = { _ in await Task.yield() }
        defer {
            lifecycle.monitorConfiguration.stopObserving()
            lifecycle.topologyInventory.cancel()
            controller.eventIntake.close()
            controller.layoutRefreshController.resetState()
        }

        // Start observing with resized already available: sampleNow posts .reconfigured(resized)
        // and updates observer baseline to resized. Before draining, screens transiently become unusable.
        lifecycle.monitorConfiguration.startObserving()
        sampledMonitors = [unusable]
        let retryScheduled = expectation(description: "Retry sleeper invoked after rejected drain")
        var didRestore = false
        lifecycle.monitorConfiguration.setRetrySleeperForTests { _ in
            if !didRestore {
                didRestore = true
                self.sampledMonitors = [resized]
                retryScheduled.fulfill()
            }
            await Task.yield()
        }

        controller.eventIntake.drainNow()
        XCTAssertEqual(controller.workspaceManager.monitors, [initial])

        await fulfillment(of: [retryScheduled], timeout: failureBound)
        // Wait briefly for the retry sampleNow() to enqueue .reconfigured(resized), then drain.
        await Task.yield()
        controller.eventIntake.drainNow()

        XCTAssertEqual(controller.workspaceManager.monitors, [resized])
    }

    func testUnlockAndWakeScheduleReconcilesMonitorConfigurationChangedWhileAsleep() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let initial = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1440)
        let updated = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 2048)

        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        lifecycle.monitorConfiguration.currentMonitorsProvider = { [updated] }
        lifecycle.topologyInventory.sampleProvider = { nil }
        lifecycle.topologyInventory.sleeper = { _ in await Task.yield() }
        defer {
            lifecycle.monitorConfiguration.stopObserving()
            lifecycle.topologyInventory.cancel()
            controller.layoutRefreshController.resetState()
        }

        lifecycle.handleSystemWake()

        XCTAssertEqual(controller.workspaceManager.monitors, [updated])
    }

    func testDisplayReconfigurationInvalidatesNiriPrimarySpansAndRequestsRelayoutForActiveWorkspaces() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let initial = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1440)
        let resized = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1920)

        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        controller.niriLayoutHandler.enableNiriLayout()
        controller.syncMonitorsToNiriEngine()
        let workspaceId = try XCTUnwrap(controller.workspaceManager.activeWorkspaceOrFirst(on: initial.id)?.id)
        let engine = try XCTUnwrap(controller.niriEngine)
        let root = engine.ensureRoot(for: workspaceId)
        let column = NiriContainer()
        column.width = .proportion(0.5)
        column.cachedWidth = 720
        column.cachedHeight = 450
        root.appendChild(column)
        let initialLayoutSeq = controller.workspaceManager.worldSeq
        lifecycle.topologyInventory.sampleProvider = { nil }
        lifecycle.topologyInventory.sleeper = { _ in await Task.yield() }
        controller.isLockScreenActive = true
        defer {
            lifecycle.topologyInventory.cancel()
            controller.layoutRefreshController.resetState()
            controller.isLockScreenActive = false
        }

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(currentMonitors: [resized])

        XCTAssertEqual(column.cachedWidth, 0)
        XCTAssertEqual(column.cachedHeight, 0)
        XCTAssertGreaterThan(controller.workspaceManager.worldSeq, initialLayoutSeq)
        let pending = try XCTUnwrap(controller.layoutRefreshController.layoutState.pendingRefresh)
        XCTAssertEqual(pending.kind, .relayout)
        XCTAssertEqual(pending.reason, .monitorSettingsChanged)
        XCTAssertTrue(pending.affectedWorkspaceIds.isEmpty)
    }

    func testDisplayReconfigurationSuppressesStalePlaceholderDisplayContextUntilFreshProjection() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "DisplayConfigurationTransientSampleTests")
        let lifecycle = controller.serviceLifecycleManager
        let initial = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1440)
        let resized = makeMonitor(displayId: 1, name: "Main", originX: 0, width: 1920)
        controller.workspaceManager.applyMonitorConfigurationChange([initial])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.activeWorkspaceOrFirst(on: initial.id)?.id)
        let token = WindowToken(pid: 88_101, windowId: 88_201)
        let initialContext = NativeFullscreenDisplayContext(
            workingFrame: controller.layoutFrames(for: initial, scale: initial.backingScale).workingFrame,
            scale: initial.backingScale
        )
        let resizedContext = NativeFullscreenDisplayContext(
            workingFrame: controller.layoutFrames(for: resized, scale: resized.backingScale).workingFrame,
            scale: resized.backingScale
        )
        let staleUpdate = NativeFullscreenPlaceholderUpdate(
            originalToken: token,
            currentToken: token,
            workspaceId: workspaceId,
            windowTitle: "Doc",
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            displayContext: initialContext,
            selected: false,
            visible: true
        )
        lifecycle.topologyInventory.sampleProvider = { nil }
        lifecycle.topologyInventory.sleeper = { _ in await Task.yield() }
        defer {
            lifecycle.topologyInventory.cancel()
            controller.nativeFullscreenPlaceholderManager.removeAll()
            controller.layoutRefreshController.resetState()
        }

        controller.nativeFullscreenPlaceholderManager.apply([staleUpdate])
        XCTAssertEqual(
            controller.nativeFullscreenPlaceholderManager.diagnosticsSnapshot().first?.appliedVisible,
            true
        )

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(currentMonitors: [resized])
        // Re-applying stale display context before relayout completes keeps placeholder hidden.
        controller.nativeFullscreenPlaceholderManager.apply([staleUpdate])
        XCTAssertEqual(
            controller.nativeFullscreenPlaceholderManager.diagnosticsSnapshot().first?.appliedVisible,
            false
        )

        let freshUpdate = NativeFullscreenPlaceholderUpdate(
            originalToken: token,
            currentToken: token,
            workspaceId: workspaceId,
            windowTitle: "Doc",
            frame: CGRect(x: 120, y: 100, width: 800, height: 400),
            displayContext: resizedContext,
            selected: false,
            visible: true
        )
        controller.nativeFullscreenPlaceholderManager.setTopologyStabilityRevealSuppressed(false)
        controller.nativeFullscreenPlaceholderManager.apply([freshUpdate])
        XCTAssertEqual(
            controller.nativeFullscreenPlaceholderManager.diagnosticsSnapshot().first?.appliedVisible,
            true
        )
    }

    func testNativeFullscreenPlaceholderClearsStaleSuppressionWhenDisplayReturnsToOriginalGeometry() {
        let initial = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1512)
        let intermediate = makeMonitor(displayId: 1, name: "Built-in", originX: 0, width: 1728)
        let controller = makeController(monitors: [initial])
        let lifecycle = controller.serviceLifecycleManager
        let workspaceId = controller.workspaceManager.activeWorkspace(on: initial.id)!.id
        let token = WindowToken(pid: 902, windowId: 78)
        let initialContext = NativeFullscreenDisplayContext(
            displayId: initial.displayId,
            frame: initial.frame,
            visibleFrame: initial.visibleFrame
        )
        let initialUpdate = NativeFullscreenPlaceholderUpdate(
            originalToken: token,
            currentToken: token,
            workspaceId: workspaceId,
            windowTitle: "Doc",
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            displayContext: initialContext,
            selected: false,
            visible: true
        )
        lifecycle.topologyInventory.sampleProvider = { nil }
        lifecycle.topologyInventory.sleeper = { _ in await Task.yield() }
        defer {
            lifecycle.topologyInventory.cancel()
            controller.nativeFullscreenPlaceholderManager.removeAll()
            controller.layoutRefreshController.resetState()
        }

        controller.nativeFullscreenPlaceholderManager.apply([initialUpdate])
        XCTAssertEqual(
            controller.nativeFullscreenPlaceholderManager.diagnosticsSnapshot().first?.appliedVisible,
            true
        )

        // Geometry changes A -> B while relayout is suppressed, then returns B -> A.
        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(currentMonitors: [intermediate])
        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(currentMonitors: [initial])
        controller.nativeFullscreenPlaceholderManager.setTopologyStabilityRevealSuppressed(false)
        controller.nativeFullscreenPlaceholderManager.apply([initialUpdate])

        XCTAssertEqual(
            controller.nativeFullscreenPlaceholderManager.diagnosticsSnapshot().first?.appliedVisible,
            true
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
