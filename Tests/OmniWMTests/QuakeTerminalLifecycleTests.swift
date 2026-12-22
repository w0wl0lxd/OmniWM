// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class QuakeTerminalLifecycleTests: XCTestCase {
    func testCustomFrameAnimateInSetsAlphaBeforeOrderFront() {
        let settings = makeSettings()
        settings.quakeTerminal.animationDuration = 0.25
        let motionPolicy = MotionPolicy(animationsEnabled: true)
        let animator = QuakeTerminalAnimator(settings: settings, motionPolicy: motionPolicy)
        let window = QuakeTerminalWindow()
        defer { window.close() }
        window.alphaValue = 1

        let screen = TestScreen(
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1080)
        )
        let customFrame = CGRect(x: 100, y: 100, width: 600, height: 400)
        var alphaAtOrderFront: CGFloat?
        var frameAtOrderFront: CGRect?

        let usedCustomFrame = animator.animateIn(
            window: window,
            screen: screen,
            customFrame: { customFrame },
            orderFront: { ordered in
                alphaAtOrderFront = ordered.alphaValue
                frameAtOrderFront = ordered.frame
            },
            completion: { _ in }
        )

        XCTAssertTrue(usedCustomFrame)
        XCTAssertEqual(alphaAtOrderFront, 0)
        XCTAssertEqual(frameAtOrderFront, customFrame)
        XCTAssertTrue(window.isAnimating)
        animator.stopAnimations(on: window)
        XCTAssertFalse(window.isAnimating)
    }

    func testWindowAnimationBehaviorIsNoneAndConstrainedWhenSettled() {
        let window = QuakeTerminalWindow()
        defer { window.close() }
        XCTAssertEqual(window.animationBehavior, .none)

        let screen = TestScreen(
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            safeAreaTop: 37
        )
        let proposedAboveNotch = CGRect(x: 200, y: 800, width: 600, height: 400)
        window.alphaValue = 1
        window.isAnimating = false
        XCTAssertEqual(
            window.constrainFrameRect(proposedAboveNotch, to: screen),
            CGRect(x: 200, y: 680, width: 600, height: 400)
        )

        window.isAnimating = true
        XCTAssertEqual(window.constrainFrameRect(proposedAboveNotch, to: screen), proposedAboveNotch)
    }

    func testWindowDidResizeDoesNotSnapWhileAnimating() async throws {
        let settings = makeSettings()
        settings.quakeTerminal.position = .bottom
        settings.quakeTerminal.widthPercent = 50
        settings.quakeTerminal.heightPercent = 40
        settings.quakeTerminal.animationDuration = 0.3

        let secondary = TestScreen(
            frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1728, y: 0, width: 2560, height: 1410)
        )
        let controller = QuakeTerminalController(
            settings: settings,
            motionPolicy: MotionPolicy(animationsEnabled: true),
            targetScreenOverrideForTests: { secondary }
        )
        defer { controller.cleanup() }
        controller.prepareWindowForTests()

        let window = try XCTUnwrap(controller.window)
        controller.animateIn()
        XCTAssertTrue(window.isAnimating)

        let offEdgeOrigin = CGPoint(x: 2368, y: -564)
        window.allowsUnconstrainedFrame = true
        window.setFrame(CGRect(origin: offEdgeOrigin, size: CGSize(width: 1280, height: 564)), display: false)
        window.allowsUnconstrainedFrame = false

        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(window.frame.origin, offEdgeOrigin)

        controller.applyGeometryToVisibleWindow()
        XCTAssertFalse(window.isAnimating)
        XCTAssertEqual(window.level, .floating)

        window.allowsUnconstrainedFrame = true
        window.setFrameOrigin(CGPoint(x: 1900, y: 0))
        window.allowsUnconstrainedFrame = false

        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(window.frame.origin, CGPoint(x: 2368, y: 0))
    }

    func testInterruptedAnimateOutPreservesOriginalRestoreTarget() {
        let settings = makeSettings()
        settings.quakeTerminal.animationDuration = 0.25
        let original = QuakeTerminalRestoreTarget.managed(WindowToken(pid: 42, windowId: 1001))
        let selfTarget = QuakeTerminalRestoreTarget.managed(WindowToken(pid: 99, windowId: 2002))
        var captureCount = 0
        var restored: [QuakeTerminalRestoreTarget] = []
        let screen = TestScreen(
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1080)
        )
        let motionPolicy = MotionPolicy(animationsEnabled: true)
        let controller = QuakeTerminalController(
            settings: settings,
            motionPolicy: motionPolicy,
            captureRestoreTarget: {
                captureCount += 1
                return captureCount == 1 ? original : selfTarget
            },
            restoreFocusTarget: { restored.append($0) },
            isWindowFocused: { _ in true },
            targetScreenOverrideForTests: { screen }
        )
        defer { controller.cleanup() }
        controller.prepareWindowForTests()

        controller.animateIn()
        controller.animateOut()
        // Interrupt in-flight animateOut before completion runs.
        controller.animateIn()
        XCTAssertTrue(restored.isEmpty)

        // Now complete dismissal synchronously and verify original target is restored.
        motionPolicy.animationsEnabled = false
        controller.animateOut()

        XCTAssertEqual(restored, [original])
    }

    func testDismissRestoresFocusDuringAsyncActivationRetryWindow() {
        let settings = makeSettings()
        let original = QuakeTerminalRestoreTarget.managed(WindowToken(pid: 77, windowId: 3003))
        var restored: [QuakeTerminalRestoreTarget] = []
        let screen = TestScreen(
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1080)
        )
        let controller = QuakeTerminalController(
            settings: settings,
            motionPolicy: MotionPolicy(animationsEnabled: false),
            captureRestoreTarget: { original },
            restoreFocusTarget: { restored.append($0) },
            isWindowFocused: { _ in false },
            isAppActiveWithoutKeyWindow: { true },
            targetScreenOverrideForTests: { screen }
        )
        defer { controller.cleanup() }
        controller.prepareWindowForTests()

        controller.animateIn()
        controller.animateOut()

        XCTAssertEqual(restored, [original])
    }

    func testDismissWithActiveClipboardPromptRestoresOriginalFocusBeforeCancellingPrompt() {
        let settings = makeSettings()
        let original = QuakeTerminalRestoreTarget.managed(WindowToken(pid: 88, windowId: 4004))
        var restored: [QuakeTerminalRestoreTarget] = []
        var promptDismissed = false
        var promptResolved: Bool?
        let screen = TestScreen(
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1080)
        )
        let controller = QuakeTerminalController(
            settings: settings,
            motionPolicy: MotionPolicy(animationsEnabled: false),
            captureRestoreTarget: { original },
            restoreFocusTarget: { restored.append($0) },
            isWindowFocused: { _ in false },
            isAppActiveWithoutKeyWindow: { false },
            targetScreenOverrideForTests: { screen }
        )
        defer { controller.cleanup() }
        controller.prepareWindowForTests()

        controller.animateIn()
        controller.clipboardPrompts.request(
            origin: NSObject(),
            isOriginAttached: { true },
            present: { _ in },
            dismiss: { promptDismissed = true },
            resolve: { promptResolved = $0 }
        )
        XCTAssertTrue(controller.clipboardPrompts.hasActivePrompt)

        controller.animateOut()

        XCTAssertTrue(promptDismissed)
        XCTAssertEqual(promptResolved, false)
        XCTAssertEqual(restored, [original])
    }

    func testCustomFrameRejectedWhenClippedByNotchOrTopBar() throws {
        let settings = makeSettings()
        settings.quakeTerminal.position = .top
        settings.quakeTerminal.widthPercent = 50
        settings.quakeTerminal.heightPercent = 50
        settings.quakeTerminalUseCustomFrame = true
        settings.quakeTerminalCustomFrame = CGRect(x: 200, y: 700, width: 600, height: 400)

        let screen = TestScreen(
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            safeAreaTop: 37
        )
        let controller = QuakeTerminalController(
            settings: settings,
            motionPolicy: MotionPolicy(animationsEnabled: false),
            topBarBottomProvider: { _ in 1052 },
            targetScreenOverrideForTests: { screen }
        )
        defer { controller.cleanup() }
        controller.prepareWindowForTests()

        controller.animateIn()

        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.frame, CGRect(x: 432, y: 526, width: 864, height: 526))
    }

    func testCustomFrameFallbackSlideOutDoesNotUseFadeOnlyBranch() throws {
        let settings = makeSettings()
        settings.quakeTerminal.position = .top
        settings.quakeTerminal.widthPercent = 50
        settings.quakeTerminal.heightPercent = 50
        settings.quakeTerminalUseCustomFrame = true
        // Custom frame belongs to another monitor so show falls back to standard slide placement.
        settings.quakeTerminalCustomFrame = CGRect(x: 3000, y: 200, width: 600, height: 400)

        let screen = TestScreen(
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1080)
        )
        let controller = QuakeTerminalController(
            settings: settings,
            motionPolicy: MotionPolicy(animationsEnabled: false),
            targetScreenOverrideForTests: { screen }
        )
        defer { controller.cleanup() }
        controller.prepareWindowForTests()

        controller.animateIn()
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.frame, CGRect(x: 432, y: 540, width: 864, height: 540))

        controller.animateOut()
        XCTAssertEqual(window.frame.origin, CGPoint(x: 432, y: 1080))
    }

    func testHideForProviderSwitchStopsAnimationsAndResetsState() throws {
        let settings = makeSettings()
        settings.quakeTerminal.animationDuration = 0.25
        let screen = TestScreen(
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1080)
        )
        let controller = QuakeTerminalController(
            settings: settings,
            motionPolicy: MotionPolicy(animationsEnabled: true),
            targetScreenOverrideForTests: { screen }
        )
        defer { controller.cleanup() }
        controller.prepareWindowForTests()

        controller.animateIn()
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(window.isAnimating)

        controller.hideForProviderSwitch()
        XCTAssertFalse(controller.visible)
        XCTAssertFalse(window.isAnimating)
        XCTAssertEqual(window.alphaValue, 1)
    }

    private func makeSettings() -> SettingsStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMQuakeLifecycleTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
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

    private final class TestScreen: NSScreen {
        private let screenFrame: CGRect
        private let screenVisibleFrame: CGRect
        private let topInset: CGFloat

        init(frame: CGRect, visibleFrame: CGRect, safeAreaTop: CGFloat = 0) {
            screenFrame = frame
            screenVisibleFrame = visibleFrame
            topInset = safeAreaTop
            super.init()
        }

        override var frame: CGRect {
            screenFrame
        }

        override var visibleFrame: CGRect {
            screenVisibleFrame
        }

        override var safeAreaInsets: NSEdgeInsets {
            NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        }
    }
}
