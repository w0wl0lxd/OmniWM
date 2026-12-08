// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

final class DwindleSplitRatioPresetTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    private func makeEngine(
        screen: CGRect,
        innerGap: CGFloat = 0
    ) -> (DwindleLayoutEngine, WorkspaceDescriptor.ID, WindowToken, WindowToken) {
        let engine = DwindleLayoutEngine()
        engine.settings.innerGap = innerGap
        let ws = WorkspaceDescriptor.ID()
        let first = WindowToken(pid: 1, windowId: 1)
        let second = WindowToken(pid: 2, windowId: 2)
        _ = engine.addWindow(token: first, to: ws, activeWindowFrame: nil)
        _ = engine.addWindow(token: second, to: ws, activeWindowFrame: nil)
        _ = engine.calculateLayout(for: ws, screen: screen)
        return (engine, ws, first, second)
    }

    func testForwardCyclesFocusedFirstChildThroughThirdsAndHalf() {
        let (engine, ws, first, second) = makeEngine(screen: screen)
        engine.setSelectedNode(engine.findNode(for: first, in: ws), in: ws)
        XCTAssertEqual(engine.root(for: ws)?.splitOrientation, .horizontal)

        XCTAssertTrue(engine.cycleSplitRatio(forward: true, in: ws))
        var frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[first]?.width ?? 0, 700)
        XCTAssertEqual(frames[second]?.minX ?? 0, 700)
        XCTAssertEqual(frames[second]?.width ?? 0, 300)

        XCTAssertTrue(engine.cycleSplitRatio(forward: true, in: ws))
        frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[first]?.width ?? 0, 300)
        XCTAssertEqual(frames[second]?.width ?? 0, 700)

        XCTAssertTrue(engine.cycleSplitRatio(forward: true, in: ws))
        frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[first]?.width ?? 0, 500)
        XCTAssertEqual(frames[second]?.width ?? 0, 500)
    }

    func testPresetAppliesToFocusedSecondChildShare() {
        let (engine, ws, first, second) = makeEngine(screen: screen)
        engine.setSelectedNode(engine.findNode(for: second, in: ws), in: ws)

        XCTAssertTrue(engine.cycleSplitRatio(forward: true, in: ws))
        XCTAssertEqual(engine.root(for: ws)?.splitRatio ?? 0, 2 - DwindleSettings.splitRatioPresets[2])
        var frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[second]?.width ?? 0, 700)
        XCTAssertEqual(frames[first]?.width ?? 0, screen.width * ((2 - DwindleSettings.splitRatioPresets[2]) / 2))

        XCTAssertTrue(engine.cycleSplitRatio(forward: false, in: ws))
        XCTAssertTrue(engine.cycleSplitRatio(forward: false, in: ws))
        XCTAssertEqual(engine.root(for: ws)?.splitRatio ?? 0, 1.4)
        frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[second]?.width ?? 0, 300)
    }

    func testVerticalSplitAppliesPresetToFocusedHeight() {
        let (engine, ws, _, second) = makeEngine(screen: screen)
        let third = WindowToken(pid: 3, windowId: 3)
        engine.setSelectedNode(engine.findNode(for: second, in: ws), in: ws)
        _ = engine.addWindow(token: third, to: ws, activeWindowFrame: nil)
        _ = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(engine.findNode(for: third, in: ws)?.parent?.splitOrientation, .vertical)
        engine.setSelectedNode(engine.findNode(for: third, in: ws), in: ws)

        XCTAssertTrue(engine.cycleSplitRatio(forward: true, in: ws))
        let frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[third]?.height ?? 0, 560)
        XCTAssertEqual(frames[second]?.height ?? 0, 240)
        XCTAssertEqual(frames[third]?.width ?? 0, 500)
    }

    func testSeedingUsesNearestPresetInFocusedSpace() {
        let (engine, ws, first, second) = makeEngine(screen: screen)
        engine.setSelectedNode(engine.findNode(for: first, in: ws), in: ws)
        XCTAssertTrue(engine.resizeFocusedWindow(by: 0.25, in: ws))
        XCTAssertEqual(engine.root(for: ws)?.splitRatio ?? 0, 1.25)

        engine.setSelectedNode(engine.findNode(for: second, in: ws), in: ws)
        XCTAssertTrue(engine.cycleSplitRatio(forward: true, in: ws))
        XCTAssertEqual(engine.root(for: ws)?.splitRatio ?? 0, 1.0)
    }

    func testInnerGapKeepsPresetSharesOnNodeRects() {
        let (engine, ws, first, second) = makeEngine(screen: screen, innerGap: 20)
        engine.setSelectedNode(engine.findNode(for: first, in: ws), in: ws)

        XCTAssertTrue(engine.cycleSplitRatio(forward: true, in: ws))
        let frames = engine.calculateLayout(for: ws, screen: screen)
        let firstFrame = frames[first] ?? .zero
        let secondFrame = frames[second] ?? .zero
        XCTAssertEqual(secondFrame.minX - firstFrame.maxX, 20)
        XCTAssertEqual(firstFrame.width + secondFrame.width + 20, 1000)
        XCTAssertGreaterThan(firstFrame.width, 2 * secondFrame.width)
    }

    func testMinimumWidthClampsPresetAndReportsNoChange() {
        let cases: [(String, CGSize?, CGSize, CGFloat, Bool, Double)] = [
            ("first backward with gap", CGSize(width: 600, height: 1), CGSize(width: 1, height: 1), 8, false, 1.208),
            ("second forward without gap", nil, CGSize(width: 450, height: 0), 0, true, 1.1)
        ]
        for (label, firstMinimum, secondMinimum, gap, forward, expectedRatio) in cases {
            let (engine, ws, first, second) = makeEngine(screen: screen, innerGap: gap)
            if let firstMinimum {
                engine.updateWindowConstraints(
                    for: first,
                    constraints: WindowSizeConstraints(minSize: firstMinimum, maxSize: .zero, isFixed: false)
                )
            }
            engine.updateWindowConstraints(
                for: second,
                constraints: WindowSizeConstraints(minSize: secondMinimum, maxSize: .zero, isFixed: false)
            )
            _ = engine.calculateLayout(for: ws, screen: screen)
            engine.setSelectedNode(engine.findNode(for: first, in: ws), in: ws)
            XCTAssertTrue(engine.cycleSplitRatio(forward: forward, in: ws), label)
            XCTAssertEqual(engine.root(for: ws)?.splitRatio ?? 0, expectedRatio, label)
            XCTAssertFalse(engine.cycleSplitRatio(forward: forward, in: ws), label)
            XCTAssertEqual(engine.root(for: ws)?.splitRatio ?? 0, expectedRatio, label)
        }
    }

    func testNonFiniteRatiosAndZeroDimensionSplitRectsFailClosed() {
        let settings = DwindleSettings()
        XCTAssertEqual(settings.clampedRatio(.nan), 1.0)
        XCTAssertEqual(settings.clampedRatio(.infinity), 1.0)
        XCTAssertEqual(settings.clampedRatio(-.infinity), 1.0)
        XCTAssertEqual(settings.ratioToFraction(.nan), 0.5)
        XCTAssertEqual(settings.resizeRatioRange(from: .nan), 0.1 ... 1.9)

        let engine = DwindleLayoutEngine()
        let zeroWidth = CGRect(x: 10, y: 20, width: 0, height: 800)
        let (h1, h2) = engine.splitRect(
            zeroWidth,
            orientation: .horizontal,
            ratio: .nan,
            minimums: (first: CGSize(width: 0, height: 0), second: CGSize(width: 0, height: 0)),
            settings: settings
        )
        XCTAssertTrue(h1.width.isFinite && h1.height.isFinite)
        XCTAssertTrue(h2.width.isFinite && h2.height.isFinite)
        XCTAssertEqual(h1.width, 0)
        XCTAssertEqual(h2.width, 0)

        let zeroHeight = CGRect(x: 10, y: 20, width: 800, height: 0)
        let (v1, v2) = engine.splitRect(
            zeroHeight,
            orientation: .vertical,
            ratio: .nan,
            minimums: (first: CGSize(width: 0, height: 0), second: CGSize(width: 0, height: 0)),
            settings: settings
        )
        XCTAssertTrue(v1.width.isFinite && v1.height.isFinite)
        XCTAssertTrue(v2.width.isFinite && v2.height.isFinite)
        XCTAssertEqual(v1.height, 0)
        XCTAssertEqual(v2.height, 0)
    }

    func testRestoreRejectsNonFiniteOrOutOfRangeSplitRatio() {
        let engine = DwindleLayoutEngine()
        let ws = WorkspaceDescriptor.ID()
        let first = WindowToken(pid: 1, windowId: 1)
        let second = WindowToken(pid: 2, windowId: 2)
        for badRatio in [CGFloat.nan, .infinity, -.infinity, -0.5, 2.5] {
            let placements: [WindowToken: PersistedDwindlePlacement] = [
                first: PersistedDwindlePlacement(
                    steps: [PersistedDwindleSplitStep(orientation: .horizontal, ratio: badRatio, childIndex: 0)],
                    memberIndex: 0,
                    isActiveMember: true
                ),
                second: PersistedDwindlePlacement(
                    steps: [PersistedDwindleSplitStep(orientation: .horizontal, ratio: badRatio, childIndex: 1)],
                    memberIndex: 0,
                    isActiveMember: true
                )
            ]
            XCTAssertFalse(engine.restoreInitialPlacements(placements, matching: [first, second], in: ws))
        }
    }
}
