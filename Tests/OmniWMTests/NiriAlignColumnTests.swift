// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
@testable import OmniWMIPC
import XCTest

@MainActor
final class NiriAlignColumnTests: XCTestCase {
    private let gap: CGFloat = 20
    private let span: CGFloat = 400
    private let workingFrame = CGRect(x: 0, y: 0, width: 1_600, height: 1_000)

    private func makeFixture(
        orientation: Monitor.Orientation,
        columnSpan: CGFloat? = nil
    ) -> (engine: NiriLayoutEngine, workspaceId: WorkspaceDescriptor.ID, context: NiriInteractionContext) {
        let engine = NiriLayoutEngine()
        engine.updateConfiguration(centerFocusedColumn: .never)
        let workspaceId = WorkspaceDescriptor.ID()
        let monitor = Monitor(
            id: Monitor.ID(displayId: 7), displayId: 7, frame: workingFrame, visibleFrame: workingFrame,
            hasNotch: false, name: "Align column"
        )
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: orientation]
        )
        for index in 0 ..< 3 {
            _ = engine.addWindow(token: WindowToken(pid: 1, windowId: index + 1), to: workspaceId, afterSelection: nil)
        }
        for column in engine.columns(in: workspaceId) {
            let resolved = columnSpan ?? span
            if orientation == .horizontal {
                column.width = .fixed(resolved)
                column.cachedWidth = resolved
            } else {
                column.height = .fixed(resolved)
                column.cachedHeight = resolved
            }
        }
        let context = NiriInteractionContext(
            workspaceId: workspaceId, motion: .disabled, workingFrame: workingFrame, gaps: gap,
            orientation: orientation
        )
        return (engine, workspaceId, context)
    }

    private func selectMiddleColumn(
        _ engine: NiriLayoutEngine,
        _ workspaceId: WorkspaceDescriptor.ID
    ) -> ViewportState {
        var state = ViewportState()
        state.activeColumnIndex = 1
        state.selectedNodeId = engine.columns(in: workspaceId)[1].windowNodes.first?.id
        return state
    }

    func testAlignStartPutsTheColumnAtTheLeadingEdgeInsideTheOuterGap() {
        for orientation in [Monitor.Orientation.horizontal, .vertical] {
            let (engine, workspaceId, context) = makeFixture(orientation: orientation)
            var state = selectMiddleColumn(engine, workspaceId)

            XCTAssertTrue(engine.alignColumn(.start, context: context, state: &state), "\(orientation)")

            XCTAssertEqual(state.viewOffset, -gap, "\(orientation)")
            XCTAssertFalse(state.preservesGestureOffset)
            XCTAssertEqual(state.activeColumnIndex, 1)
        }
    }

    func testAlignEndPutsTheColumnAtTheTrailingEdgeInsideTheOuterGap() {
        for orientation in [Monitor.Orientation.horizontal, .vertical] {
            let (engine, workspaceId, context) = makeFixture(orientation: orientation)
            var state = selectMiddleColumn(engine, workspaceId)
            let areaSpan = orientation == .horizontal ? workingFrame.width : workingFrame.height

            XCTAssertTrue(engine.alignColumn(.end, context: context, state: &state), "\(orientation)")

            XCTAssertEqual(state.viewOffset, -(areaSpan - gap - span), "\(orientation)")
        }
    }

    func testAlignKeepsTheOffsetOfAColumnThatFillsTheArea() {
        for orientation in [Monitor.Orientation.horizontal, .vertical] {
            let areaSpan = orientation == .horizontal ? workingFrame.width : workingFrame.height
            let (engine, workspaceId, context) = makeFixture(orientation: orientation, columnSpan: areaSpan)
            var state = selectMiddleColumn(engine, workspaceId)

            XCTAssertTrue(engine.alignColumn(.start, context: context, state: &state))
            let start = state.viewOffset
            XCTAssertTrue(engine.alignColumn(.end, context: context, state: &state))

            XCTAssertEqual(state.viewOffset, start, "\(orientation)")
        }
    }

    func testAlignWithoutColumnsChangesNothing() {
        let engine = NiriLayoutEngine()
        let context = NiriInteractionContext(
            workspaceId: WorkspaceDescriptor.ID(), motion: .disabled, workingFrame: workingFrame, gaps: gap,
            orientation: .horizontal
        )
        var state = ViewportState()
        state.preservesGestureOffset = true
        state.viewOffset = -100
        let before = state

        XCTAssertFalse(engine.alignColumn(.start, context: context, state: &state))
        XCTAssertEqual(state, before)
    }

    func testAlignCommandsReachTheSameFocusNavigationActionsFromIPC() {
        XCTAssertEqual(HotkeyCommand(ipc: .alignColumnLeft), .focusNavigation(.alignColumnLeft))
        XCTAssertEqual(HotkeyCommand(ipc: .alignColumnRight), .focusNavigation(.alignColumnRight))
        XCTAssertEqual(FocusNavigationAction.alignColumnLeft.ipcCommandName(), .focus(.alignColumnLeft))
        XCTAssertEqual(FocusNavigationAction.alignColumnRight.ipcCommandName(), .focus(.alignColumnRight))
        XCTAssertEqual(FocusNavigationAction.alignColumnLeft.compatibility, .niri)
    }

    func testAlignActionsAreCatalogedAndCenterIdsAreUnchanged() {
        let ids = Set(ActionCatalog.allSpecs().map(\.id))
        XCTAssertTrue(ids.isSuperset(of: [
            "alignColumnLeft",
            "alignColumnRight",
            "centerColumn",
            "centerVisibleColumns"
        ]))
        XCTAssertEqual(ActionCatalog.spec(for: .focusNavigation(.alignColumnLeft))?.id, "alignColumnLeft")
        XCTAssertEqual(ActionCatalog.spec(for: .focusNavigation(.alignColumnRight))?.id, "alignColumnRight")
        XCTAssertEqual(ActionCatalog.spec(for: .focusNavigation(.centerColumn))?.id, "centerColumn")
    }
}
