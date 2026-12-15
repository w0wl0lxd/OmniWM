// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation
@testable import OmniWM
import OmniWMAutomation
import OmniWMIPC
import XCTest

@MainActor
final class FocusBorderReliabilityTests: XCTestCase {
    // MARK: - PR #10: Deferred Retry Raise Bail-Out & Guard Continuation

    func testDispatchRetryRaiseReturnsFalseWhenTargetIsSuppressedByMacOS() throws {
        var queuedRaises: [(job: RunLoopJob, completion: @MainActor @Sendable () -> Void)] = []
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "FocusBorderReliabilityRetrySuppressed",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in },
                enqueueRetryRaise: { _, _, job, _, completion in
                    queuedRaises.append((job, completion))
                    return true
                }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let source = addWindow(pid: 891_001, windowId: 891_101, to: workspaceId, controller: controller)
        let target = addWindow(pid: 891_002, windowId: 891_102, to: workspaceId, controller: controller)
        XCTAssertTrue(
            controller.workspaceManager.confirmManagedFocus(
                source, in: workspaceId, activateWorkspaceOnMonitor: false
            )
        )

        let request = try XCTUnwrap(controller.focusWindow(target, raisesWindow: false, defersRetryRaise: true))
        controller.workspaceManager.setWindowMinimized(true, token: target)
        XCTAssertTrue(controller.isManagedWindowSuppressedByMacOS(target))

        let liveRequest = try XCTUnwrap(controller.intentLedger.activeManagedRequest(requestId: request.requestId))
        XCTAssertFalse(controller.dispatchRetryRaise(for: liveRequest, refronting: true))
        XCTAssertFalse(controller.retryManagedFocusFronting(liveRequest))
        XCTAssertTrue(queuedRaises.isEmpty)
    }

    func testDeferredRetryRaisePostCompletionGuardFailureAdvancesRetryCountWhenRefronting() throws {
        var queuedRaises: [(job: RunLoopJob, completion: @MainActor @Sendable () -> Void)] = []
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "FocusBorderReliabilityRetryContinuation",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in },
                enqueueRetryRaise: { _, _, job, _, completion in
                    queuedRaises.append((job, completion))
                    return true
                }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let target = addWindow(pid: 891_003, windowId: 891_103, to: workspaceId, controller: controller)
        let request = try XCTUnwrap(controller.focusWindow(target, raisesWindow: false, defersRetryRaise: true))
        XCTAssertEqual(controller.intentLedger.activeManagedRequest?.retryCount, 0)

        XCTAssertTrue(controller.retryManagedFocusFronting(request))
        XCTAssertEqual(queuedRaises.count, 1)

        controller.workspaceManager.setWindowMinimized(true, token: target)
        queuedRaises[0].completion()

        let updated = try XCTUnwrap(controller.intentLedger.activeManagedRequest(requestId: request.requestId))
        XCTAssertEqual(updated.retryCount, 1)
    }

    // MARK: - PR #36: Native Fullscreen Fast-Return Deferral & Self-Clearing Fix

    func testDirectFocusWindowToNativeFullscreenPlaceholderDefersFastReturnAndSurvivesWorkspaceNotification()
        async throws
    {
        let display = NiriGatherFixture.monitor(displayId: 1)
        let secondaryDisplay = NiriGatherFixture.monitor(
            displayId: 2,
            x: display.frame.maxX
        )
        let base = try NiriGatherFixture(
            prefix: "FocusBorderReliabilityFullscreenDeferral",
            monitors: [display, secondaryDisplay],
            workspaces: [
                .init(name: "1", monitor: display),
                .init(name: "2", monitor: display),
                .init(name: "3", monitor: secondaryDisplay),
                .init(name: "4", monitor: secondaryDisplay)
            ]
        )
        let controller = base.controller
        let (desktop, fullscreen, secondaryOther) = (base.workspace("1"), base.workspace("2"), base.workspace("4"))
        base.add([1], to: desktop)
        base.add([2], to: fullscreen)
        XCTAssertTrue(base.manager.setActiveWorkspace(fullscreen, on: display.id))
        try confirmFocus(2, on: "2", in: base)
        XCTAssertTrue(base.manager.requestNativeFullscreenEnter(base.token(2), in: fullscreen))
        XCTAssertTrue(base.manager.markNativeFullscreenSuspended(base.token(2)))
        XCTAssertTrue(base.manager.setActiveWorkspace(desktop, on: display.id))
        try confirmFocus(1, on: "1", in: base)
        XCTAssertTrue(base.manager.showsNativeFullscreenPlaceholder(for: base.token(2)))

        let (source, target) = (base.token(1), base.token(2))
        var topology = SpaceTopology(
            displays: [.init(displayIdentifier: display.id.scriptIdentifier, spaceIds: [1, 2], currentSpaceId: 2)],
            activeSpaceId: 2,
            fullscreenSpaceIds: [2],
            windowSpace: [source.windowId: 1, target.windowId: 2]
        )
        base.manager.commitSpaceTopology(topology)
        let now = controller.intentLedger.clock()
        controller.intentLedger.clock = { now }
        _ = controller.intentLedger.beginManagedRequest(token: source, workspaceId: desktop)
        XCTAssertNotNil(controller.intentLedger.confirmManagedRequest(token: source, source: .focusedWindowChanged))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        let before = base.focusRecorder.operations.count
        XCTAssertTrue(base.manager.setActiveWorkspace(fullscreen, on: display.id))
        controller.focusWindow(target)

        let pending = try XCTUnwrap(controller.deferredNativeFullscreenFocus)
        XCTAssertEqual(pending.source, source)
        XCTAssertEqual(pending.space, 2)
        XCTAssertFalse(pending.hasResumed)
        XCTAssertEqual(base.manager.externalFocusToken, target)
        XCTAssertEqual(Array(base.focusRecorder.operations.dropFirst(before)), [])

        // A workspace selection change on another monitor fires `selectionChanged` while
        // `display` still shows `fullscreen`; deferred fullscreen focus must survive.
        XCTAssertTrue(base.manager.setActiveWorkspace(secondaryOther, on: secondaryDisplay.id))
        XCTAssertEqual(controller.deferredNativeFullscreenFocus?.source, source)

        topology.displays[0].currentSpaceId = 1
        topology.activeSpaceId = 1
        base.manager.commitSpaceTopology(topology)
        controller.resumeDeferredNativeFullscreenFocus()

        XCTAssertEqual(
            Array(base.focusRecorder.operations.dropFirst(before)),
            ["focusSpecificWindow \(target.windowId)", "raiseWindow"]
        )
        XCTAssertEqual(controller.deferredNativeFullscreenFocus?.hasResumed, true)
    }

    func testSwitchingToDifferentWorkspaceClearsDeferredNativeFullscreenFocus() async throws {
        let display = NiriGatherFixture.monitor(displayId: 1)
        let base = try NiriGatherFixture(
            prefix: "FocusBorderReliabilityFullscreenClear",
            monitors: [display],
            workspaces: ["1", "2", "3"].map { .init(name: $0, monitor: display) }
        )
        let controller = base.controller
        let (desktop, fullscreen, other) = (base.workspace("1"), base.workspace("2"), base.workspace("3"))
        base.add([1], to: desktop)
        base.add([2], to: fullscreen)
        XCTAssertTrue(base.manager.setActiveWorkspace(fullscreen, on: display.id))
        try confirmFocus(2, on: "2", in: base)
        XCTAssertTrue(base.manager.requestNativeFullscreenEnter(base.token(2), in: fullscreen))
        XCTAssertTrue(base.manager.markNativeFullscreenSuspended(base.token(2)))
        XCTAssertTrue(base.manager.setActiveWorkspace(desktop, on: display.id))
        try confirmFocus(1, on: "1", in: base)

        let (source, target) = (base.token(1), base.token(2))
        let topology = SpaceTopology(
            displays: [.init(displayIdentifier: display.id.scriptIdentifier, spaceIds: [1, 2], currentSpaceId: 2)],
            activeSpaceId: 2,
            fullscreenSpaceIds: [2],
            windowSpace: [source.windowId: 1, target.windowId: 2]
        )
        base.manager.commitSpaceTopology(topology)
        let now = controller.intentLedger.clock()
        controller.intentLedger.clock = { now }
        _ = controller.intentLedger.beginManagedRequest(token: source, workspaceId: desktop)
        XCTAssertNotNil(controller.intentLedger.confirmManagedRequest(token: source, source: .focusedWindowChanged))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        XCTAssertTrue(base.manager.setActiveWorkspace(fullscreen, on: display.id))
        controller.focusWindow(target)
        XCTAssertNotNil(controller.deferredNativeFullscreenFocus)

        XCTAssertTrue(base.manager.setActiveWorkspace(other, on: display.id))
        XCTAssertNil(controller.deferredNativeFullscreenFocus)
    }

    func testResumeDeferredNativeFullscreenFocusClearsPendingWhenFrontingIsRejected() async throws {
        let display = NiriGatherFixture.monitor(displayId: 1)
        let base = try NiriGatherFixture(
            prefix: "FocusBorderReliabilityFullscreenResumeRejected",
            monitors: [display],
            workspaces: ["1", "2"].map { .init(name: $0, monitor: display) }
        )
        let controller = base.controller
        let (desktop, fullscreen) = (base.workspace("1"), base.workspace("2"))
        base.add([1], to: desktop)
        base.add([2], to: fullscreen)
        XCTAssertTrue(base.manager.setActiveWorkspace(fullscreen, on: display.id))
        try confirmFocus(2, on: "2", in: base)
        XCTAssertTrue(base.manager.requestNativeFullscreenEnter(base.token(2), in: fullscreen))
        XCTAssertTrue(base.manager.markNativeFullscreenSuspended(base.token(2)))
        XCTAssertTrue(base.manager.setActiveWorkspace(desktop, on: display.id))
        try confirmFocus(1, on: "1", in: base)

        let (source, target) = (base.token(1), base.token(2))
        var topology = SpaceTopology(
            displays: [.init(displayIdentifier: display.id.scriptIdentifier, spaceIds: [1, 2], currentSpaceId: 2)],
            activeSpaceId: 2,
            fullscreenSpaceIds: [2],
            windowSpace: [source.windowId: 1, target.windowId: 2]
        )
        base.manager.commitSpaceTopology(topology)
        let now = controller.intentLedger.clock()
        controller.intentLedger.clock = { now }
        _ = controller.intentLedger.beginManagedRequest(token: source, workspaceId: desktop)
        XCTAssertNotNil(controller.intentLedger.confirmManagedRequest(token: source, source: .focusedWindowChanged))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        XCTAssertTrue(base.manager.setActiveWorkspace(fullscreen, on: display.id))
        controller.focusWindow(target)
        XCTAssertNotNil(controller.deferredNativeFullscreenFocus)

        // Block window fronting via a foreignTransientUI lease so performWindowFronting returns false.
        controller.focusPolicyEngine.beginLease(
            owner: .foreignTransientUI,
            reason: "foreign_menu",
            duration: nil
        )
        let before = base.focusRecorder.operations.count
        topology.displays[0].currentSpaceId = 1
        topology.activeSpaceId = 1
        base.manager.commitSpaceTopology(topology)
        controller.resumeDeferredNativeFullscreenFocus()

        XCTAssertEqual(Array(base.focusRecorder.operations.dropFirst(before)), [])
        XCTAssertNil(controller.deferredNativeFullscreenFocus)
        XCTAssertFalse(controller.deferFullscreenDepartureEcho(source))
    }

    // MARK: - PR #28: Extended Browser PiP Exclusions

    func testExtendedBrowserPictureInPictureSurfacesAreClassifiedAsExternal() {
        let policy = WindowEligibilityPolicy(
            hiddenTitleBarFullscreenButtonOptionalBundleIds: [],
            hiddenTitleBarNonStandardSubroleBundleIds: [],
            inputMethodBundleIds: []
        )
        let cases: [(bundleId: String, title: String)] = [
            ("org.mozilla.firefoxdeveloperedition", "Picture-in-Picture"),
            ("org.mozilla.nightly", "Picture-in-Picture"),
            ("one.ablaze.floorp", "Picture-in-Picture"),
            ("net.waterfox.waterfox", "Picture-in-Picture"),
            ("company.thebrowser.Browser", "Picture in Picture"),
            ("com.vivaldi.Vivaldi", "Picture-in-picture"),
            ("com.operasoftware.Opera", "Picture-in-Picture"),
            ("org.chromium.Chromium", "Picture-in-picture"),
            ("com.google.Chrome.beta", "Picture-in-picture"),
            ("com.google.Chrome.canary", "Picture-in-picture"),
            ("com.brave.Browser.beta", "Picture-in-picture"),
            ("com.brave.Browser.nightly", "Picture-in-picture"),
            ("com.microsoft.edgemac.Beta", "Picture in Picture"),
            ("com.microsoft.edgemac.Canary", "Picture in Picture")
        ]

        for entry in cases {
            XCTAssertTrue(policy.requiresPictureInPictureTitle(for: entry.bundleId), entry.bundleId)
            let pipFacts = makeWindowFacts(bundleId: entry.bundleId, title: entry.title)
            XCTAssertTrue(policy.isExternalSurface(pipFacts), "\(entry.bundleId) / \(entry.title)")
            let normalFacts = makeWindowFacts(bundleId: entry.bundleId, title: "Docs - \(entry.bundleId)")
            XCTAssertFalse(policy.isExternalSurface(normalFacts), entry.bundleId)
        }
    }

    // MARK: - PR #8b: Reject Column Index 0

    func testMoveColumnToIndexRejectsZeroAndNegativeIndicesAndAcceptsOneBased() {
        XCTAssertNil(HotkeyCommand(ipc: IPCColumnCommand.moveToIndex(columnIndex: 0)))
        XCTAssertNil(HotkeyCommand(ipc: IPCColumnCommand.moveToIndex(columnIndex: -1)))
        XCTAssertEqual(
            HotkeyCommand(ipc: IPCColumnCommand.moveToIndex(columnIndex: 1)),
            .column(.moveToIndex(1))
        )
        XCTAssertEqual(
            HotkeyCommand(ipc: IPCColumnCommand.moveToIndex(columnIndex: 4)),
            .column(.moveToIndex(4))
        )
    }

    // MARK: - PR #22: Empty Override Cleanup

    func testUpdatingMonitorOverridesWithEmptySettingsRemovesExistingOverride() {
        let monitor = Monitor(
            id: .init(displayId: 77),
            displayId: 77,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            hasNotch: false,
            name: "Override Cleanup Display"
        )
        let niri = NiriSettings()
        niri.update(MonitorNiriSettings(monitorName: monitor.name, visibleContainerCount: 3), for: monitor)
        XCTAssertEqual(niri.monitorOverrides.count, 1)

        niri.update(MonitorNiriSettings(monitorName: monitor.name), for: monitor)
        XCTAssertTrue(niri.monitorOverrides.isEmpty)

        let dwindle = DwindlePreferences(gaps: GapSettings())
        dwindle.update(MonitorDwindleSettings(monitorName: monitor.name, smartSplit: true), for: monitor)
        XCTAssertEqual(dwindle.monitorOverrides.count, 1)

        dwindle.update(MonitorDwindleSettings(monitorName: monitor.name), for: monitor)
        XCTAssertTrue(dwindle.monitorOverrides.isEmpty)
    }

    // MARK: - Border Z-Order Pop Fix

    private final class NonOrderingBorderLayerPanel: BorderLayerPanel {
        override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}

        override func orderFront(_ sender: Any?) {}
    }

    func testBorderWindowUnhideOrdersDirectlyAboveTargetWithoutRedundantBelowOrder() throws {
        var orderCalls: [(windowId: UInt32, targetWindowId: UInt32, order: SkyLightWindowOrder)] = []
        var panels: [NonOrderingBorderLayerPanel] = []
        let operations = BorderWindow.Operations(
            createLayerPanel: { frame in
                _ = NSApplication.shared
                guard let panel = NonOrderingBorderLayerPanel(frame: frame, prefersNativeRim: true) else {
                    return nil
                }
                panels.append(panel)
                return panel
            },
            excludeFromScreencaptureSelection: { _ in },
            queryWindowInfoDeferred: { WindowServerInfo(id: $0, pid: 1234, level: 0, frame: .zero) },
            backingScaleForFrame: { _ in
                BorderWindow.Display(scale: 2, screenFrame: CGRect(x: 0, y: 0, width: 3000, height: 2000))
            },
            orderWindow: { wid, targetWid, order in
                orderCalls.append((wid, targetWid, order))
            },
            orderPanel: { panel, place, targetWid in
                orderCalls.append((UInt32(panel.windowNumber), targetWid, place == .above ? .above : .below))
            }
        )
        let config = BorderConfig(
            enabled: true,
            width: 4,
            color: SettingsColor(red: 1, green: 0, blue: 0, alpha: 1)
        )
        let border = BorderWindow(config: config, operations: operations)
        defer { border.destroy() }
        let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        let token = WindowToken(pid: 1234, windowId: 77)

        XCTAssertTrue(border.update(frame: frame, targetToken: token, ordersAboveTarget: true))
        border.hide()
        orderCalls.removeAll()

        XCTAssertTrue(border.update(frame: frame, targetToken: token, ordersAboveTarget: true))

        XCTAssertEqual(orderCalls.map(\.order), [.above, .above])
        XCTAssertEqual(orderCalls.map(\.targetWindowId), [77, 77])
        XCTAssertFalse(panels.isEmpty)
    }

    // MARK: - FFM Motion, Sub-Pixel Jitter & Transient Surface Guards

    func testFocusFollowsMouseSkipsWhileWorkspaceAnimationDriverHasMotion() throws {
        var focusedTokens: [WindowToken] = []
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "FocusBorderReliabilityFFMMotion",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusedTokens.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { _ in }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.setFocusFollowsMouse(true)
        controller.niriLayoutHandler.enableNiriLayout()
        let monitor = try XCTUnwrap(controller.workspaceManager.monitor(for: workspaceId))
        let targetFrame = CGRect(
            x: monitor.visibleFrame.minX + 60,
            y: monitor.visibleFrame.minY + 60,
            width: 240,
            height: 180
        )
        let target = addWindow(pid: 891_020, windowId: 891_120, to: workspaceId, controller: controller)
        let node = try XCTUnwrap(controller.niriEngine?.addWindow(token: target, to: workspaceId, afterSelection: nil))
        node.frame = targetFrame
        node.renderedFrame = targetFrame

        var nextViewport = ViewportState()
        nextViewport.springOffset(to: 240)
        controller.workspaceManager.animationDriver.reconcileViewportCommit(
            workspaceId: workspaceId,
            previous: ViewportState(),
            next: nextViewport,
            transition: nextViewport.offsetTransition,
            at: CACurrentMediaTime()
        )
        XCTAssertTrue(controller.workspaceManager.animationDriver.hasMotion(in: workspaceId))
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast

        controller.mouseEventHandler.dispatchMouseMoved(at: targetFrame.center)
        XCTAssertTrue(focusedTokens.isEmpty)

        controller.workspaceManager.removeAnimationMotions(for: [workspaceId])
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast
        controller.mouseEventHandler.dispatchMouseMoved(at: targetFrame.center)
        XCTAssertEqual(focusedTokens, [target])
    }

    func testFocusFollowsMouseIgnoresSubPixelJitterAfterKeyboardFocusUntilPointerMoves() throws {
        var focusedTokens: [WindowToken] = []
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "FocusBorderReliabilityFFMJitter",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusedTokens.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { _ in }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.setFocusFollowsMouse(true)
        controller.niriLayoutHandler.enableNiriLayout()
        let monitor = try XCTUnwrap(controller.workspaceManager.monitor(for: workspaceId))
        let firstFrame = CGRect(
            x: monitor.visibleFrame.minX + 40,
            y: monitor.visibleFrame.minY + 40,
            width: 220,
            height: 160
        )
        let secondFrame = firstFrame.offsetBy(dx: 260, dy: 0)
        let first = addWindow(pid: 891_021, windowId: 891_121, to: workspaceId, controller: controller)
        let second = addWindow(pid: 891_022, windowId: 891_122, to: workspaceId, controller: controller)
        let firstNode = try XCTUnwrap(
            controller.niriEngine?.addWindow(token: first, to: workspaceId, afterSelection: nil)
        )
        let secondNode = try XCTUnwrap(
            controller.niriEngine?.addWindow(token: second, to: workspaceId, afterSelection: firstNode.id)
        )
        firstNode.frame = firstFrame
        firstNode.renderedFrame = firstFrame
        secondNode.frame = secondFrame
        secondNode.renderedFrame = secondFrame

        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast
        controller.mouseEventHandler.dispatchMouseMoved(at: firstFrame.center)
        XCTAssertEqual(focusedTokens, [first])
        controller.workspaceManager.removeAnimationMotions(for: [workspaceId])

        controller.focusWindow(second, origin: .keyboardOrProgrammatic)
        focusedTokens.removeAll()
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast

        controller.mouseEventHandler.dispatchMouseMoved(at: firstFrame.center)
        controller.mouseEventHandler.dispatchMouseMoved(
            at: CGPoint(x: firstFrame.center.x + 1.0, y: firstFrame.center.y)
        )
        XCTAssertTrue(focusedTokens.isEmpty)
        XCTAssertNil(controller.mouseEventHandler.latestFocusFollowsMouseToken())

        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast
        controller.mouseEventHandler.dispatchMouseMoved(
            at: CGPoint(x: firstFrame.center.x + 5.0, y: firstFrame.center.y)
        )
        XCTAssertEqual(focusedTokens, [first])
        XCTAssertEqual(controller.mouseEventHandler.latestFocusFollowsMouseToken(), first)
    }

    func testFocusFollowsMouseKeyboardAnchorClearsWhenPointerMovesDuringAnimation() throws {
        var focusedTokens: [WindowToken] = []
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "FocusBorderReliabilityFFMAnchorAnimation",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusedTokens.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { _ in }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.setFocusFollowsMouse(true)
        controller.niriLayoutHandler.enableNiriLayout()
        let monitor = try XCTUnwrap(controller.workspaceManager.monitor(for: workspaceId))
        let firstFrame = CGRect(
            x: monitor.visibleFrame.minX + 40,
            y: monitor.visibleFrame.minY + 40,
            width: 220,
            height: 160
        )
        let secondFrame = firstFrame.offsetBy(dx: 260, dy: 0)
        let first = addWindow(pid: 891_025, windowId: 891_125, to: workspaceId, controller: controller)
        let second = addWindow(pid: 891_026, windowId: 891_126, to: workspaceId, controller: controller)
        let firstNode = try XCTUnwrap(
            controller.niriEngine?.addWindow(token: first, to: workspaceId, afterSelection: nil)
        )
        let secondNode = try XCTUnwrap(
            controller.niriEngine?.addWindow(token: second, to: workspaceId, afterSelection: firstNode.id)
        )
        firstNode.frame = firstFrame
        firstNode.renderedFrame = firstFrame
        secondNode.frame = secondFrame
        secondNode.renderedFrame = secondFrame

        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast
        controller.mouseEventHandler.dispatchMouseMoved(at: firstFrame.center)
        controller.focusWindow(second, origin: .keyboardOrProgrammatic)
        XCTAssertNotNil(controller.mouseEventHandler.focusFollowsMouseKeyboardAnchor)
        focusedTokens.removeAll()

        var nextViewport = ViewportState()
        nextViewport.springOffset(to: 240)
        controller.workspaceManager.animationDriver.reconcileViewportCommit(
            workspaceId: workspaceId,
            previous: ViewportState(),
            next: nextViewport,
            transition: nextViewport.offsetTransition,
            at: CACurrentMediaTime()
        )
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast
        controller.mouseEventHandler.dispatchMouseMoved(
            at: CGPoint(x: firstFrame.center.x + 10.0, y: firstFrame.center.y)
        )
        XCTAssertTrue(focusedTokens.isEmpty)
        XCTAssertNil(controller.mouseEventHandler.focusFollowsMouseKeyboardAnchor)

        controller.workspaceManager.removeAnimationMotions(for: [workspaceId])
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast
        controller.mouseEventHandler.dispatchMouseMoved(at: firstFrame.center)
        XCTAssertEqual(focusedTokens, [first])
    }

    func testFocusFollowsMouseDoesNotStealFocusWhileSystemModalSurfaceIsActive() throws {
        var focusedTokens: [WindowToken] = []
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "FocusBorderReliabilityFFMModal",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusedTokens.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { _ in }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.setFocusFollowsMouse(true)
        controller.niriLayoutHandler.enableNiriLayout()
        let monitor = try XCTUnwrap(controller.workspaceManager.monitor(for: workspaceId))
        let targetFrame = CGRect(
            x: monitor.visibleFrame.minX + 60,
            y: monitor.visibleFrame.minY + 60,
            width: 240,
            height: 180
        )
        let modalOwner = addWindow(pid: 891_023, windowId: 891_123, to: workspaceId, controller: controller)
        let other = addWindow(pid: 891_024, windowId: 891_124, to: workspaceId, controller: controller)
        let otherNode = try XCTUnwrap(
            controller.niriEngine?.addWindow(token: other, to: workspaceId, afterSelection: nil)
        )
        otherNode.frame = targetFrame
        otherNode.renderedFrame = targetFrame

        XCTAssertTrue(
            controller.workspaceManager.confirmManagedFocus(
                modalOwner, in: workspaceId, activateWorkspaceOnMonitor: false
            )
        )
        controller.workspaceManager.setSystemModalFocus(modalOwner)
        XCTAssertTrue(controller.isSystemModalFocusActive)
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast

        controller.mouseEventHandler.dispatchMouseMoved(at: targetFrame.center)
        XCTAssertTrue(focusedTokens.isEmpty)

        controller.workspaceManager.setSystemModalFocus(nil)
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast
        controller.mouseEventHandler.dispatchMouseMoved(at: targetFrame.center)
        XCTAssertEqual(focusedTokens, [other])
    }

    func testFocusFollowsMouseSuppressedDuringNativeTitleBarDwindleLiveDrag() throws {
        var focusedTokens: [WindowToken] = []
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "FocusBorderReliabilityFFMInteractiveGesture",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusedTokens.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { _ in }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.setFocusFollowsMouse(true)
        controller.niriLayoutHandler.enableNiriLayout()
        let monitor = try XCTUnwrap(controller.workspaceManager.monitor(for: workspaceId))
        let targetFrame = CGRect(
            x: monitor.visibleFrame.minX + 60,
            y: monitor.visibleFrame.minY + 60,
            width: 240,
            height: 180
        )
        let target = addWindow(pid: 891_027, windowId: 891_127, to: workspaceId, controller: controller)
        let node = try XCTUnwrap(controller.niriEngine?.addWindow(token: target, to: workspaceId, afterSelection: nil))
        node.frame = targetFrame
        node.renderedFrame = targetFrame

        var drag = MouseInputState.NativeTitleBarDrag(token: target)
        drag.dwindleLiveDrag = true
        controller.mouseEventHandler.state.nativeTitleBarDrag = drag
        XCTAssertTrue(controller.mouseEventHandler.isInteractiveGestureActive)
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast

        controller.mouseEventHandler.dispatchMouseMoved(at: targetFrame.center)
        XCTAssertTrue(focusedTokens.isEmpty)
        XCTAssertNil(controller.mouseEventHandler.latestFocusFollowsMouseToken())

        controller.mouseEventHandler.state.nativeTitleBarDrag = nil
        XCTAssertFalse(controller.mouseEventHandler.isInteractiveGestureActive)
        controller.mouseEventHandler.state.lastFocusFollowsMouseTime = .distantPast
        controller.mouseEventHandler.dispatchMouseMoved(at: targetFrame.center)
        XCTAssertEqual(focusedTokens, [target])
        XCTAssertEqual(controller.mouseEventHandler.latestFocusFollowsMouseToken(), target)
    }

    // MARK: - Helpers

    private func addWindow(
        pid: pid_t,
        windowId: Int,
        to workspaceId: WorkspaceDescriptor.ID,
        controller: WMController,
        mode: TrackedWindowMode = .tiling
    ) -> WindowToken {
        controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId,
            mode: mode
        )
    }

    private func confirmFocus(_ window: Int, on name: String, in base: NiriGatherFixture) throws {
        let workspaceId = base.workspace(name)
        let monitor = try XCTUnwrap(base.manager.monitorId(for: workspaceId))
        base.select(window, in: workspaceId)
        _ = base.manager.confirmManagedFocus(
            base.token(window), in: workspaceId, onMonitor: monitor, activateWorkspaceOnMonitor: false
        )
        XCTAssertEqual(base.manager.nativeManagedFocusToken, base.token(window))
    }

    private func makeWindowFacts(bundleId: String, title: String) -> WindowRuleFacts {
        WindowRuleFacts(
            appName: "Browser",
            ax: AXWindowFacts(
                role: kAXWindowRole as String,
                subrole: kAXStandardWindowSubrole as String,
                title: title,
                hasCloseButton: true,
                hasFullscreenButton: true,
                fullscreenButtonEnabled: true,
                hasZoomButton: true,
                hasMinimizeButton: true,
                appPolicy: .regular,
                bundleId: bundleId,
                attributeFetchSucceeded: true,
                isMain: false,
                isModal: false
            ),
            sizeConstraints: nil,
            windowServer: nil
        )
    }
}
