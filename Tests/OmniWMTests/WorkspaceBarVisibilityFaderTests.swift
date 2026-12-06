// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceBarVisibilityFaderTests: XCTestCase {
    private let id = Monitor.ID(displayId: 92_501)
    private var clock: FakeClock!
    private var fader: WorkspaceBarVisibilityFader!
    private var panel: NSPanel!
    private var fades: [(alpha: CGFloat, seconds: TimeInterval)] = []

    @MainActor
    private final class FakeClock {
        private(set) var waits: [Duration] = []
        private var sleepers: [CheckedContinuation<Void, Never>] = []

        func sleep(_ duration: Duration) async {
            waits.append(duration)
            await withCheckedContinuation { sleepers.append($0) }
        }

        func advance() {
            let ready = sleepers
            sleepers = []
            for sleeper in ready {
                sleeper.resume()
            }
        }
    }

    override func setUp() async throws {
        clock = FakeClock()
        fades = []
        fader = WorkspaceBarVisibilityFader()
        fader.sleep = { [clock] duration in await clock!.sleep(duration) }
        fader.fade = { [unowned self] window, alpha, seconds in
            window.alphaValue = alpha
            fades.append((alpha, seconds))
        }
        panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 24), styleMask: [], backing: .buffered, defer: true
        )
    }

    override func tearDown() async throws {
        fader.cancelAll()
        await settle()
        clock.advance()
        await settle()
        panel.orderOut(nil)
        panel = nil
    }

    private func settle() async {
        for _ in 0 ..< 20 {
            await Task.yield()
        }
    }

    private func apply(_ visible: Bool, animated: Bool = true, speed: Double = 1) {
        fader.apply(visible: visible, on: id, panels: [panel], animated: animated, speed: speed)
    }

    func testRevealOrdersFrontAtZeroAlphaAndFadesToOne() {
        apply(true)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertEqual(fades.map(\.alpha), [1])
        apply(true)
        XCTAssertEqual(fades.count, 1, "a repeated reveal must not restart the fade")
    }

    func testHideKeepsThePanelUntilTheFadeEnds() async {
        apply(true)
        apply(false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 0)
        XCTAssertEqual(fader.hidingIds, [id])
        apply(false)
        XCTAssertEqual(fades.map(\.alpha), [1, 0], "a repeated hide must not restart the fade")
        await settle()
        XCTAssertTrue(panel.isVisible)
        clock.advance()
        await settle()
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertTrue(fader.hidingIds.isEmpty)
    }

    func testRevealDuringTheHideFadeKeepsThePanel() async {
        apply(true)
        apply(false)
        await settle()
        apply(true)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertTrue(fader.hidingIds.isEmpty)
        clock.advance()
        await settle()
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
    }

    func testRapidTogglesEndInTheLastRequestedState() async {
        apply(true)
        for _ in 0 ..< 5 {
            apply(false)
            await settle()
            apply(true)
            await settle()
        }
        apply(false)
        await settle()
        clock.advance()
        await settle()
        XCTAssertFalse(panel.isVisible)
        apply(true)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
        clock.advance()
        await settle()
        XCTAssertTrue(panel.isVisible, "an old hide must not order out a newer reveal")
    }

    func testReducedMotionChangesVisibilityAtOnce() {
        apply(true, animated: false)
        XCTAssertTrue(panel.isVisible)
        apply(false, animated: false)
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(fades.isEmpty)
        XCTAssertTrue(fader.hidingIds.isEmpty)
    }

    func testTurningAnimationOffMidFadeFinishesTheHide() {
        apply(true)
        apply(false)
        apply(false, animated: false)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertTrue(fader.hidingIds.isEmpty)
    }

    func testAnimationSpeedScalesTheFade() {
        apply(true, speed: 2)
        XCTAssertEqual(fades.last?.seconds ?? 0, WorkspaceBarVisibilityFader.fadeSeconds / 2, accuracy: 1e-9)
    }

    func testHidingAHiddenPanelDoesNothing() {
        apply(false)
        XCTAssertTrue(fades.isEmpty)
        XCTAssertTrue(fader.hidingIds.isEmpty)
    }
}
