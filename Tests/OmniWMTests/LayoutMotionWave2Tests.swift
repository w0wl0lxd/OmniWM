// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class LayoutMotionWave2Tests: XCTestCase {
    // MARK: - W2-W2-LAYOUT-MOTION-RACES-16

    func testQuietArrivalInsertedBeforeActiveColumnRebasesViewOffset() throws {
        let controller = WindowAdmissionTestSupport.controller()
        defer { controller.layoutRefreshController.resetState() }
        controller.niriLayoutHandler.enableNiriLayout()
        let monitor = makeMonitor(displayId: 742, size: CGSize(width: 1200, height: 800), name: "Wave2 Quiet Arrival")
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let engine = try XCTUnwrap(controller.niriEngine)
        controller.workspaceManager.withEngineMutationScope {
            engine.syncWorkspaceAssignments([(workspaceId: workspaceId, monitor: monitor)])
        }
        controller.layoutRefreshController.layoutState.hasCompletedInitialRefresh = true

        let tokens = (1 ... 3).map { WindowToken(pid: 742_001, windowId: 742_100 + $0) }
        for token in tokens {
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        }
        let initialPlan = try XCTUnwrap(controller.workspaceManager.withBatchedLayoutBuild {
            controller.niriLayoutHandler.layoutWithNiriEngine(activeWorkspaces: [workspaceId])
        }.first)
        XCTAssertTrue(controller.layoutRefreshController.executeLayoutPlan(initialPlan))

        let firstNode = try XCTUnwrap(engine.findNode(for: tokens[0], in: workspaceId))
        controller.settings.focus.clickFocusWithoutScrolling = true
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { state in
            state.activeColumnIndex = 2
            state.selectedNodeId = firstNode.id
            state.clickFocusedNodeId = firstNode.id
            state.jumpOffset(to: -100)
        }

        let gap = controller.innerGap(for: monitor, scale: monitor.backingScale)
        let viewOriginBefore = horizontalViewOrigin(
            state: controller.workspaceManager.niriViewportState(for: workspaceId),
            columns: engine.columns(in: workspaceId),
            gap: gap
        )

        let quietToken = WindowToken(pid: 742_001, windowId: 742_104)
        _ = WindowAdmissionTestSupport.track(quietToken, in: workspaceId, controller: controller)
        controller.workspaceManager.quietArrivalTokens.insert(quietToken)

        let planAfter = try XCTUnwrap(controller.workspaceManager.withBatchedLayoutBuild {
            controller.niriLayoutHandler.layoutWithNiriEngine(activeWorkspaces: [workspaceId])
        }.first)
        XCTAssertTrue(controller.layoutRefreshController.executeLayoutPlan(planAfter))
        let stateAfter = controller.workspaceManager.niriViewportState(for: workspaceId)
        XCTAssertEqual(stateAfter.activeColumnIndex, 3)
        let viewOriginAfter = horizontalViewOrigin(
            state: stateAfter,
            columns: engine.columns(in: workspaceId),
            gap: gap
        )
        XCTAssertEqual(viewOriginAfter, viewOriginBefore, accuracy: 1.0)
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-19

    func testOffsetMoveAnimCurrentRejectsNearCompleteSpringAndUsesClock() throws {
        let clock = AnimationClock()
        let container = NiriContainer()
        let config = SpringConfig(dampingRatio: 1.0, stiffness: 800.0, epsilon: 0.0001, velocityEpsilon: 0.01)
        container.animateMoveFrom(
            displacement: CGPoint(x: 200, y: 0),
            clock: clock,
            config: config,
            displayRefreshRate: 60.0,
            animated: true
        )

        XCTAssertTrue(container.offsetMoveAnimCurrent(100, orientation: .horizontal, at: clock.now()))
        XCTAssertEqual(container.moveAnimation?.fromOffset ?? 0, 300, accuracy: 0.5)

        let animation = try XCTUnwrap(container.moveAnimation?.animation)
        let nearEndAnimation = SpringAnimation(
            from: 1,
            to: 0,
            initialVelocity: 0,
            startTime: clock.now() - animation.duration + 0.01,
            config: config,
            displayRefreshRate: 60.0
        )
        container.moveAnimation = MoveAnimation(animation: nearEndAnimation, fromOffset: 300)
        XCTAssertFalse(container.offsetMoveAnimCurrent(150, orientation: .horizontal, at: clock.now()))
        XCTAssertEqual(container.moveAnimation?.fromOffset ?? 0, 300, accuracy: 0.5)

        let finishedAnimation = SpringAnimation(
            from: 1,
            to: 0,
            initialVelocity: 0,
            startTime: clock.now() - animation.duration - 0.5,
            config: config,
            displayRefreshRate: 60.0
        )
        container.moveAnimation = MoveAnimation(animation: finishedAnimation, fromOffset: 300)
        XCTAssertFalse(container.offsetMoveAnimCurrent(150, orientation: .horizontal, at: clock.now()))
        XCTAssertNil(container.moveAnimation)
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-13

    func testNarrowStripGestureSnapDoesNotInvertBoundsPastLeadingEdge() {
        let first = NiriContainer()
        first.cachedWidth = 400
        let second = NiriContainer()
        second.cachedWidth = 400
        let columns = [first, second]
        let gap: CGFloat = 8

        var state = ViewportState()
        state.activeColumnIndex = 0
        state.jumpOffset(to: -gap)
        state.endGesture(
            currentOffset: -400,
            projectedOffset: -1200,
            columns: columns,
            geometry: NiriViewportGeometry(gap: gap, viewportSpan: 2000, orientation: .horizontal),
            motion: .disabled,
            snapToColumn: true,
            centerMode: .never,
            alwaysCenterSingleColumn: false
        )

        let viewStart = horizontalViewOrigin(state: state, columns: columns, gap: gap)
        XCTAssertEqual(viewStart, -gap, accuracy: 0.001)
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-17

    func testParkedVerticalColumnFinishesHeightAnimationImmediately() throws {
        let engine = NiriLayoutEngine()
        let workspaceId = WorkspaceDescriptor.ID()
        let monitor = makeMonitor(displayId: 743, size: CGSize(width: 900, height: 1440), name: "Wave2 Portrait")
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: .vertical]
        )
        _ = engine.addWindow(token: WindowToken(pid: 743_001, windowId: 743_101), to: workspaceId, afterSelection: nil)
        let column = try XCTUnwrap(engine.columns(in: workspaceId).first)

        let clock = AnimationClock(time: 50.0)
        column.cachedHeight = 400
        column.isParked = true
        XCTAssertTrue(column.animateHeightTo(
            newHeight: 700, clock: clock, config: .niriWindowMovement, displayRefreshRate: 60.0, animated: true
        ))
        XCTAssertTrue(column.hasHeightAnimationRunning)

        XCTAssertFalse(engine.tickAllColumnAnimations(in: workspaceId, at: 50.016))
        XCTAssertFalse(column.hasHeightAnimationRunning)
        XCTAssertEqual(column.cachedHeight, 700, accuracy: 0.001)
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-14

    func testSingleWindowScrollRectRecomputesAfterWorkingAreaChange() throws {
        let engine = NiriLayoutEngine()
        engine.edgeOverscroll = .enabled(visibleFraction: 0.2)
        engine.singleWindowFit = SingleWindowFit(mode: .custom, width: 400, height: 300)
        let workspaceId = WorkspaceDescriptor.ID()
        let initialFrame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let monitor = makeMonitor(displayId: 744, size: initialFrame.size, name: "Wave2 Single Window")
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: .horizontal]
        )
        _ = engine.addWindow(token: WindowToken(pid: 744_001, windowId: 744_101), to: workspaceId, afterSelection: nil)

        var state = ViewportState()
        _ = engine.calculateLayout(
            state: state, workspaceId: workspaceId, monitorFrame: initialFrame,
            gaps: (horizontal: 10, vertical: 10), orientation: .horizontal
        )
        let column = try XCTUnwrap(engine.columns(in: workspaceId).first)
        XCTAssertEqual(column.frame, CGRect(x: 300, y: 250, width: 400, height: 300))

        let resizedFrame = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let scrollRect = try XCTUnwrap(engine.singleWindowScrollRect(
            in: workspaceId, workingFrame: resizedFrame, gaps: LayoutGaps(horizontal: 10, vertical: 10)
        ))
        XCTAssertEqual(scrollRect, CGRect(x: 600, y: 350, width: 400, height: 300))

        let resizedContext = NiriInteractionContext(
            workspaceId: workspaceId, motion: .disabled, workingFrame: resizedFrame, gaps: 10, orientation: .horizontal
        )
        XCTAssertEqual(engine.singleWindowGestureOrigin(context: resizedContext), -600, accuracy: 0.001)

        engine.singleWindowFit = .fullScreen
        let fillRect = try XCTUnwrap(engine.singleWindowScrollRect(
            in: workspaceId, workingFrame: initialFrame, gaps: LayoutGaps(horizontal: 10, vertical: 10)
        ))
        XCTAssertEqual(fillRect, initialFrame)
        XCTAssertTrue(engine.alignColumn(.center, context: resizedContext, state: &state))
        XCTAssertEqual(state.viewOffset, 0, accuracy: 0.001)

        // Large outer gaps (> innerGap + 16) with fullscreenUsesOuterGaps == false:
        // singleWindowScrollRect and singleWindowGestureOrigin must preserve borderSafeFillFrame.
        let largeOuterWorkingFrame = CGRect(x: 80, y: 80, width: 840, height: 640)
        let borderSafeFillFrame = CGRect(x: 4, y: 4, width: 992, height: 792)
        let largeOuterArea = WorkingAreaContext(
            workingFrame: largeOuterWorkingFrame,
            singleWindowFrame: largeOuterWorkingFrame,
            borderSafeFillFrame: borderSafeFillFrame,
            fullscreenLayoutFrame: initialFrame,
            viewFrame: initialFrame,
            scale: 2.0
        )
        _ = engine.calculateCombinedLayoutUsingPools(
            in: workspaceId,
            monitor: monitor,
            gaps: LayoutGaps(horizontal: 10, vertical: 10),
            state: state,
            workingArea: largeOuterArea,
            recordsPresentationGeometry: true
        )
        XCTAssertEqual(column.frame, borderSafeFillFrame)
        let borderSafeRect = try XCTUnwrap(engine.singleWindowScrollRect(
            in: workspaceId,
            workingFrame: largeOuterWorkingFrame,
            gaps: LayoutGaps(horizontal: 10, vertical: 10),
            workingArea: largeOuterArea
        ))
        XCTAssertEqual(borderSafeRect, borderSafeFillFrame)
        let largeOuterContext = NiriInteractionContext(
            workspaceId: workspaceId,
            motion: .disabled,
            workingFrame: largeOuterWorkingFrame,
            gaps: 10,
            orientation: .horizontal,
            workingArea: largeOuterArea
        )
        XCTAssertEqual(
            engine.singleWindowGestureOrigin(context: largeOuterContext),
            largeOuterWorkingFrame.minX - borderSafeFillFrame.minX,
            accuracy: 0.001
        )
        // Without explicit workingArea, the recorded WorkingAreaContext still validates matching workingFrame,
        // while a resized workingFrame recomputes cleanly.
        let recordedFallbackRect = try XCTUnwrap(engine.singleWindowScrollRect(
            in: workspaceId,
            workingFrame: largeOuterWorkingFrame,
            gaps: LayoutGaps(horizontal: 10, vertical: 10)
        ))
        XCTAssertEqual(recordedFallbackRect, borderSafeFillFrame)
        let resizedAfterFillRect = try XCTUnwrap(engine.singleWindowScrollRect(
            in: workspaceId,
            workingFrame: resizedFrame,
            gaps: LayoutGaps(horizontal: 10, vertical: 10)
        ))
        XCTAssertEqual(resizedAfterFillRect, resizedFrame)
    }

    // MARK: - W1-D01-LAYOUT-ENGINES-14

    func testDwindleSwapLeafTilesSeedsMovementFrameUnderActiveToken() throws {
        let engine = DwindleLayoutEngine()
        let workspaceId = WorkspaceDescriptor.ID()
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        engine.animationClock = AnimationClock(time: 100.0)

        let inactiveMember = WindowToken(pid: 746_001, windowId: 746_101)
        let activeMember = WindowToken(pid: 746_001, windowId: 746_102)
        let neighborToken = WindowToken(pid: 746_002, windowId: 746_201)

        _ = engine.addWindow(token: inactiveMember, to: workspaceId, activeWindowFrame: nil)
        _ = engine.addWindow(token: activeMember, to: workspaceId, activeWindowFrame: nil)
        _ = engine.calculateLayout(for: workspaceId, screen: screen)
        XCTAssertTrue(engine.groupWindow(direction: .left, in: workspaceId))
        _ = engine.addWindow(token: neighborToken, to: workspaceId, activeWindowFrame: nil)
        _ = engine.calculateLayout(for: workspaceId, screen: screen)

        let state = try XCTUnwrap(engine.existingState(for: workspaceId))
        let groupedLeaf = try XCTUnwrap(state.leafByToken[activeMember])
        XCTAssertEqual(groupedLeaf.tile?.activeToken, activeMember)
        groupedLeaf.animateFrom(
            oldFrame: CGRect(x: 0, y: 0, width: 300, height: 800),
            newFrame: CGRect(x: 0, y: 0, width: 500, height: 800),
            startTime: 100.0,
            config: .hyprlandDwindle,
            animated: true
        )

        XCTAssertTrue(engine.swapLeafTiles(of: inactiveMember, and: neighborToken, in: workspaceId))
        XCTAssertNotNil(state.pendingMovementFrameSeeds[activeMember])
        XCTAssertNil(state.pendingMovementFrameSeeds[inactiveMember])
    }

    // MARK: - W1-D01-LAYOUT-ENGINES-09

    func testStretchColumnClearsCentreCycleAndSpanBeforeFull() throws {
        let engine = NiriLayoutEngine()
        let workspaceId = WorkspaceDescriptor.ID()
        let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let monitor = makeMonitor(displayId: 747, size: frame.size, name: "Wave2 Stretch")
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: .horizontal]
        )
        _ = engine.addWindow(token: WindowToken(pid: 747_001, windowId: 747_101), to: workspaceId, afterSelection: nil)
        _ = engine.addWindow(token: WindowToken(pid: 747_001, windowId: 747_102), to: workspaceId, afterSelection: nil)

        var state = ViewportState()
        let context = NiriInteractionContext(
            workspaceId: workspaceId, motion: .disabled, workingFrame: frame, gaps: 10, orientation: .horizontal
        )
        engine.resolvePrimaryContainerSpans(in: workspaceId, workingFrame: frame, gaps: 10, orientation: .horizontal)
        let column = try XCTUnwrap(engine.columns(in: workspaceId).first)
        column.centreCycle = ColumnCentreCycle(
            orientation: .horizontal, centre: 300, columnIndex: 0, followedPresetIndex: 0, presetStop: 0,
            spec: column.width, presetIndex: column.presetWidthIdx, isFullSpan: false,
            span: 10 ... 600, widthRecheckMidpoint: nil
        )
        column.spanBeforeFull = ColumnSpanBeforeFull(
            orientation: .horizontal, spec: .proportion(0.5), presetIndex: 1, hadManualSpan: false, centre: 300
        )

        let stretch = try XCTUnwrap(engine.columnStretchToScreenEdge(
            column, towardTrailingEdge: true, context: context, state: state
        ))
        engine.stretchColumn(column, to: stretch, towardTrailingEdge: true, context: context, state: &state)

        XCTAssertNil(column.centreCycle)
        XCTAssertNil(column.spanBeforeFull)
    }

    // MARK: - W2-W2-LAYOUT-MOTION-RACES-15

    func testRemovalViewportCorrectionWithOverscrollUsesDisplayScale() throws {
        let engine = NiriLayoutEngine()
        engine.edgeOverscroll = .enabled(visibleFraction: 0.25)
        let workspaceId = WorkspaceDescriptor.ID()
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let monitor = makeMonitor(displayId: 748, size: frame.size, backingScale: 1.0, name: "Wave2 1x Scale")
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: .horizontal]
        )
        for index in 1 ... 2 {
            _ = engine.addWindow(
                token: WindowToken(pid: 748_001, windowId: 748_100 + index), to: workspaceId, afterSelection: nil
            )
        }
        let columns = engine.columns(in: workspaceId)
        for column in columns {
            column.cachedWidth = 400
        }
        let context = NiriInteractionContext(
            workspaceId: workspaceId, motion: .enabled, workingFrame: frame, gaps: 10, orientation: .horizontal
        )
        let geometry = NiriViewportGeometry(
            gap: 10, viewportSpan: 1000, orientation: .horizontal, edgeOverscroll: engine.edgeOverscroll
        )
        let bounds = try XCTUnwrap(geometry.overscrollBounds(columns: columns, using: \.settledWidth))
        var state = ViewportState()
        state.activeColumnIndex = 0
        state.preservesGestureOffset = true
        state.jumpOffset(to: bounds.lowerBound - 0.75)

        XCTAssertTrue(engine.correctViewportAfterColumnRemoval(context: context, state: &state))
        XCTAssertEqual(state.viewOffset, bounds.lowerBound, accuracy: 0.001)
        let expectedSpring = 0.75 >= (1.0 / max(engine.displayScale(in: workspaceId), 1.0))
        let isSpring: Bool = if case .spring = state.offsetTransition.kind { true } else { false }
        XCTAssertEqual(isSpring, expectedSpring)
    }

    private func makeMonitor(
        displayId: CGDirectDisplayID,
        size: CGSize,
        backingScale: CGFloat = 2.0,
        name: String
    ) -> Monitor {
        let rect = CGRect(origin: .zero, size: size)
        return Monitor(
            id: Monitor.ID(displayId: displayId),
            displayId: displayId,
            frame: rect,
            visibleFrame: rect,
            hasNotch: false,
            backingScale: backingScale,
            name: name
        )
    }

    private func horizontalViewOrigin(state: ViewportState, columns: [NiriContainer], gap: CGFloat) -> CGFloat {
        state.containerPosition(
            at: state.activeColumnIndex,
            containers: columns,
            gap: gap,
            sizeKeyPath: \.cachedWidth
        ) + state.viewOffset
    }
}
