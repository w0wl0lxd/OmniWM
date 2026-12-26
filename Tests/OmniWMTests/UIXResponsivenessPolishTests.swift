// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Carbon
@testable import OmniWM
import XCTest

@MainActor
final class UIXResponsivenessPolishTests: XCTestCase {
    func testCommandPalettePanelDurationsScaleInverselyWithAnimationSpeed() {
        let motionPolicy = MotionPolicy(animationsEnabled: true, animationSpeed: 1.0)
        let panel = CommandPalettePanel(motionPolicy: motionPolicy, registry: OwnedWindowRegistry(), pointer: .init())

        XCTAssertEqual(panel.effectiveRevealDuration, CommandPalettePanel.revealDuration, accuracy: 1e-9)
        XCTAssertEqual(panel.effectiveExpansionDuration, CommandPalettePanel.expansionDuration, accuracy: 1e-9)
        XCTAssertEqual(panel.effectiveDismissalDuration, CommandPalettePanel.dismissalDuration, accuracy: 1e-9)

        motionPolicy.animationSpeed = 2.0
        XCTAssertEqual(panel.effectiveRevealDuration, CommandPalettePanel.revealDuration / 2.0, accuracy: 1e-9)
        XCTAssertEqual(panel.effectiveExpansionDuration, CommandPalettePanel.expansionDuration / 2.0, accuracy: 1e-9)
        XCTAssertEqual(panel.effectiveDismissalDuration, CommandPalettePanel.dismissalDuration / 2.0, accuracy: 1e-9)

        motionPolicy.animationSpeed = 0.5
        XCTAssertEqual(panel.effectiveRevealDuration, CommandPalettePanel.revealDuration * 2.0, accuracy: 1e-9)
        XCTAssertEqual(panel.effectiveExpansionDuration, CommandPalettePanel.expansionDuration * 2.0, accuracy: 1e-9)
        XCTAssertEqual(panel.effectiveDismissalDuration, CommandPalettePanel.dismissalDuration * 2.0, accuracy: 1e-9)
    }

    func testCommandPaletteFocusSessionUsesManagedFocusWithoutRaisingUnrelatedWindows() throws {
        var focusedTargets: [(pid: pid_t, windowId: UInt32)] = []
        var raisedCount = 0
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UIXResponsivenessPolishTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(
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
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusedTargets.append((pid, windowId))
                },
                raiseWindow: { _ in
                    raisedCount += 1
                }
            )
        )
        let app = NSRunningApplication.current
        let pid = app.processIdentifier
        let windowId = 95_001
        let monitor = Monitor(
            id: .init(displayId: 95_000),
            displayId: 95_000,
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            hasNotch: false,
            name: "Test"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        controller.workspaceManager.assignWorkspaceToMonitor(workspaceId, monitorId: monitor.id)
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceId, on: monitor.id))
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )

        var environment = CommandPaletteEnvironment()
        environment.runningApplication = { queriedPid in queriedPid == pid ? app : nil }
        environment.frontmostApplication = { app }
        environment.ownBundleIdentifier = { "org.example.other" }
        let session = CommandPaletteFocusSession(environment: environment)
        session.begin(wmController: controller)

        let target = CommandPaletteFocusTarget(
            app: CommandPaletteAppSnapshot(app: app),
            focusedWindow: nil,
            focusedWindowID: UInt32(windowId)
        )
        XCTAssertTrue(session.focus(target: target))
        XCTAssertEqual(controller.workspaceManager.pendingFocusedToken, token)
        XCTAssertEqual(raisedCount, 0)
        XCTAssertEqual(focusedTargets.last?.pid, pid)
        XCTAssertEqual(focusedTargets.last?.windowId, UInt32(windowId))
    }

    func testOverviewAcceptsNavigationSearchAndActivateKeysWhileOpening() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "UIXResponsivenessOverview")
        controller.motionPolicy.animationsEnabled = true
        let screenFrame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let monitor = Monitor(
            id: .init(displayId: 96_001),
            displayId: 96_001,
            frame: screenFrame,
            visibleFrame: screenFrame,
            hasNotch: false,
            name: "Overview"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        controller.workspaceManager.assignWorkspaceToMonitor(workspaceId, monitorId: monitor.id)
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceId, on: monitor.id))
        let handles = try (0 ..< 2).map { index -> WindowHandle in
            let pid = pid_t(96_100 + index)
            let windowId = 96_200 + index
            let token = controller.workspaceManager.addWindow(
                AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
                pid: pid,
                windowId: windowId,
                to: workspaceId
            )
            return try XCTUnwrap(controller.workspaceManager.handle(for: token))
        }
        var environment = OverviewEnvironment()
        environment.windowTitle = { entry in entry.token == handles[0].id ? "Alpha" : "Beta" }
        environment.windowFrame = { _ in CGRect(x: 10, y: 10, width: 500, height: 400) }
        let overview = OverviewController(
            wmController: controller,
            motionPolicy: controller.motionPolicy,
            environment: environment,
            animationInstaller: { _, _, _ in true },
            animationMediaTimeProvider: { 0 }
        )
        defer { overview.completeCloseTransition(targetWindow: nil) }

        overview.open()
        guard case .opening = overview.state else {
            return XCTFail("Expected overview to be in .opening state")
        }
        let initialSelection = try XCTUnwrap(overview.selectedWindowHandle)

        let tabEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\t",
            charactersIgnoringModifiers: "\t",
            isARepeat: false,
            keyCode: UInt16(kVK_Tab)
        ))
        XCTAssertTrue(overview.input.handleKeyDown(tabEvent))
        let cycledSelection = try XCTUnwrap(overview.selectedWindowHandle)
        XCTAssertNotEqual(cycledSelection, initialSelection)

        let searchEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "b",
            charactersIgnoringModifiers: "b",
            isARepeat: false,
            keyCode: UInt16(kVK_ANSI_B)
        ))
        XCTAssertTrue(overview.input.handleKeyDown(searchEvent))
        XCTAssertEqual(overview.input.searchQuery, "b")

        let returnEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: UInt16(kVK_Return)
        ))
        XCTAssertTrue(overview.input.handleKeyDown(returnEvent))
        guard case let .closing(target) = overview.state else {
            return XCTFail("Expected Return during .opening to begin closing to the selected window")
        }
        XCTAssertEqual(target, handles[1])
    }

    func testWindowSwitcherPresentsImmediatelyWhileColdFirstFramesArePending() async throws {
        let registry = OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "UIXResponsivenessSwitcher",
            ownedWindowRegistry: registry
        )
        controller.settings.windowSwitcher.enabled = true
        let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let monitor = Monitor(
            id: .init(displayId: 97_001),
            displayId: 97_001,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "Switcher"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let token = WindowToken(pid: 97_100, windowId: 97_200)
        _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .windowSwitcher, hasCaptureAccess: { true })
        let switcher = WindowSwitcherController(
            controller: controller,
            previewCapture: capture,
            hasCaptureAccess: { true }
        )
        defer {
            switcher.shutdown()
            driver.finish()
        }

        switcher.handle(.begin(reverse: false, scope: .activeWorkspace))

        XCTAssertTrue(switcher.isVisible)
        let panel = try XCTUnwrap(registry.visibleWindows().first as? WindowSwitcherPanel)
        XCTAssertTrue(panel.isVisible)
        try await driver.waitForStarts(1)
        XCTAssertTrue(capture.hasPendingFirstFrames)
        XCTAssertTrue(panel.isVisible)
    }

    func testWorkspaceBarHoverPreviewOpenDelayIsSnappy() {
        XCTAssertEqual(WorkspaceBarHoverPreviewController.openDelay, .milliseconds(220))
    }

    func testShellTooltipClampsOriginWithinAllFourVisibleBounds() {
        let visible = CGRect(x: 100, y: 50, width: 800, height: 600)
        let size = CGSize(width: 120, height: 30)

        let topRightOverflow = ShellTooltip.clampedOrigin(CGPoint(x: 950, y: 700), size: size, in: visible)
        XCTAssertEqual(topRightOverflow.x, visible.maxX - size.width)
        XCTAssertEqual(topRightOverflow.y, visible.maxY - size.height)

        let bottomLeftOverflow = ShellTooltip.clampedOrigin(CGPoint(x: 20, y: 10), size: size, in: visible)
        XCTAssertEqual(bottomLeftOverflow.x, visible.minX)
        XCTAssertEqual(bottomLeftOverflow.y, visible.minY)

        let oversized = ShellTooltip.clampedOrigin(
            CGPoint(x: 500, y: 400),
            size: CGSize(width: 1000, height: 900),
            in: visible
        )
        XCTAssertEqual(oversized, visible.origin)
    }
}
