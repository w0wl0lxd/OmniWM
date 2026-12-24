// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
struct NiriStripFixture {
    let engine: NiriLayoutEngine
    let workspaceId: WorkspaceDescriptor.ID
    let tokens: [WindowToken]
    let workingFrame: CGRect
    let gap: CGFloat
    var state: ViewportState
}

@MainActor
extension XCTestCase {
    func makeNiriStripFixture(
        spans: [CGFloat],
        activeIndex: Int,
        viewportWidth: CGFloat = 1000,
        height: CGFloat = 800,
        gap: CGFloat = 10,
        centerMode: CenterFocusedColumn = .never,
        visibleContainerCount: Int = 2
    ) -> NiriStripFixture {
        let engine = NiriLayoutEngine(visibleContainerCount: visibleContainerCount)
        engine.updateConfiguration(centerFocusedColumn: centerMode)
        let workspaceId = WorkspaceDescriptor.ID()
        let workingFrame = CGRect(x: 0, y: 0, width: viewportWidth, height: height)
        let monitor = Monitor(
            id: Monitor.ID(displayId: 77_100),
            displayId: 77_100,
            frame: workingFrame,
            visibleFrame: workingFrame,
            hasNotch: false,
            name: "Niri transition test"
        )
        engine.syncWorkspaceAssignments(
            [(workspaceId: workspaceId, monitor: monitor)],
            orientations: [monitor.id: .horizontal]
        )

        var tokens: [WindowToken] = []
        for index in spans.indices {
            let token = WindowToken(pid: 77_100, windowId: index + 1)
            _ = engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
            tokens.append(token)
        }

        let columns = engine.columns(in: workspaceId)
        for (column, span) in zip(columns, spans) {
            column.width = .fixed(span)
            column.cachedWidth = span
        }

        var state = ViewportState()
        state.activeColumnIndex = activeIndex
        state.selectedNodeId = columns[activeIndex].windowNodes.first?.id
        state.viewOffset = 0

        return NiriStripFixture(
            engine: engine,
            workspaceId: workspaceId,
            tokens: tokens,
            workingFrame: workingFrame,
            gap: gap,
            state: state
        )
    }

    func makeNiriStripContext(
        _ fixture: NiriStripFixture,
        motion: MotionSnapshot = .enabled
    ) -> NiriInteractionContext {
        NiriInteractionContext(
            workspaceId: fixture.workspaceId,
            motion: motion,
            workingFrame: fixture.workingFrame,
            gaps: fixture.gap,
            orientation: .horizontal
        )
    }
}
