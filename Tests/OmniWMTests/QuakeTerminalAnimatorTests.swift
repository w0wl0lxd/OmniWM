// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class QuakeTerminalAnimatorTests: XCTestCase {
    func testZeroOrNonFiniteAnimationDurationCompletesImmediatelyWithoutStuckAnimatingFlag() {
        let screen = FakeScreen(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let durations: [Double] = [0, -0.5, .nan, .infinity]

        for duration in durations {
            let settings = makeSettings()
            settings.quakeTerminal.animationDuration = duration
            let motionPolicy = MotionPolicy()
            let animator = QuakeTerminalAnimator(settings: settings, motionPolicy: motionPolicy)
            let window = QuakeTerminalWindow()
            defer { window.close() }

            var inPhases: [QuakeTerminalAnimator.CompletionPhase] = []
            animator.animateIn(
                window: window,
                screen: screen,
                customFrame: { nil },
                orderFront: { _ in },
                completion: { inPhases.append($0) }
            )
            XCTAssertEqual(inPhases, [.immediate], "animateIn duration=\(duration)")
            XCTAssertFalse(window.isAnimating, "animateIn isAnimating duration=\(duration)")

            var outPhases: [QuakeTerminalAnimator.CompletionPhase] = []
            animator.animateOut(
                window: window,
                screen: { screen },
                completion: { outPhases.append($0) }
            )
            XCTAssertEqual(outPhases, [.immediate], "animateOut duration=\(duration)")
            XCTAssertFalse(window.isAnimating, "animateOut isAnimating duration=\(duration)")
        }
    }

    func testAnimateOutUsesSlidePlacementWhenCustomFrameDoesNotFitCurrentScreen() {
        let externalFrame = CGRect(x: 2000, y: 200, width: 800, height: 500)
        let builtIn = FakeScreen(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let settings = makeSettings()
        settings.quakeTerminal.position = .top
        settings.quakeTerminal.widthPercent = 50
        settings.quakeTerminal.heightPercent = 50
        settings.quakeTerminal.animationDuration = 0
        settings.quakeTerminalUseCustomFrame = true
        settings.quakeTerminalCustomFrame = externalFrame

        let animator = QuakeTerminalAnimator(settings: settings, motionPolicy: MotionPolicy())
        let window = QuakeTerminalWindow()
        defer { window.close() }

        var phases: [QuakeTerminalAnimator.CompletionPhase] = []
        animator.animateOut(
            window: window,
            screen: { builtIn },
            completion: { phases.append($0) }
        )

        XCTAssertEqual(phases, [.immediate])
        XCTAssertEqual(window.alphaValue, 0)
        XCTAssertEqual(window.frame.origin.y, builtIn.visibleFrame.maxY)
    }

    func testAnimateOutCompletesImmediatelyWhenNoScreenExists() {
        let settings = makeSettings()
        settings.quakeTerminal.animationDuration = 0.2
        let animator = QuakeTerminalAnimator(settings: settings, motionPolicy: MotionPolicy())
        let window = QuakeTerminalWindow()
        defer { window.close() }

        var phases: [QuakeTerminalAnimator.CompletionPhase] = []
        animator.animateOut(
            window: window,
            screen: { nil },
            completion: { phases.append($0) }
        )

        XCTAssertEqual(phases, [.immediate])
        XCTAssertFalse(window.isAnimating)
    }

    func testQuakeTerminalWindowDisablesReleaseWhenClosed() {
        let window = QuakeTerminalWindow()
        XCTAssertFalse(window.isReleasedWhenClosed)
        window.close()
    }

    func testCustomFrameFadeAnimationsMarkWindowAsAnimating() {
        let screen = FakeScreen(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let customFrame = CGRect(x: 200, y: 200, width: 640, height: 360)
        let settings = makeSettings()
        settings.quakeTerminal.animationDuration = 0.2
        settings.quakeTerminalUseCustomFrame = true
        settings.quakeTerminalCustomFrame = customFrame
        let animator = QuakeTerminalAnimator(settings: settings, motionPolicy: MotionPolicy())
        let window = QuakeTerminalWindow()
        defer {
            animator.invalidate()
            window.close()
        }

        animator.animateIn(
            window: window,
            screen: screen,
            customFrame: { customFrame },
            orderFront: { _ in },
            completion: { _ in }
        )
        XCTAssertTrue(window.isAnimating)

        window.isAnimating = false
        animator.animateOut(
            window: window,
            screen: { screen },
            completion: { _ in }
        )
        XCTAssertTrue(window.isAnimating)
    }

    private func makeSettings() -> SettingsStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMQuakeAnimatorTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.removeItem(at: root)
            }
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

    private final class FakeScreen: NSScreen {
        private let screenFrame: CGRect
        private let screenVisibleFrame: CGRect

        init(frame: CGRect, visibleFrame: CGRect) {
            screenFrame = frame
            screenVisibleFrame = visibleFrame
            super.init()
        }

        override var frame: CGRect {
            screenFrame
        }

        override var visibleFrame: CGRect {
            screenVisibleFrame
        }

        override var safeAreaInsets: NSEdgeInsets {
            NSEdgeInsets()
        }
    }
}
