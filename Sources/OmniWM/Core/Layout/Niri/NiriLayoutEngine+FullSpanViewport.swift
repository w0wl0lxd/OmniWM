// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

// Port of upstream 6707dfea4. Instead of the upstream discard hooks in WorldStore and the gesture
// path, the restore records the selection and the offset that the full-span toggle left behind.
// A restore applies only when both are unchanged, so a scroll or a focus change in between wins.
struct NiriFullSpanViewportRestore {
    let columnId: NodeId
    let orientation: Monitor.Orientation
    let offset: CGFloat
    let preservesOverscroll: Bool
    let selectedNodeId: NodeId?
    var fullSpanOffset: CGFloat?
}

extension NiriLayoutEngine {
    func prepareFullSpanViewportRestore(
        for column: NiriContainer, context: NiriInteractionContext, state: borrowing ViewportState
    ) -> NiriFullSpanViewportRestore? {
        guard let workspace = states[context.workspaceId] else { return nil }
        let columns = workspace.root.columns
        let activeIndex = state.activeColumnIndex
        let selection = state.selectedNodeId
        let isAnchor = columns.count > 1 && columns.indices.contains(activeIndex)
            && columns[activeIndex] === column
            && (selection == nil || column.windowNodes.contains { $0.id == selection })
        let isFullSpan = context.orientation == .horizontal ? column.isFullWidth : column.isFullHeight
        if isFullSpan {
            guard let restore = workspace.fullSpanViewportRestore, restore.columnId == column.id,
                  restore.orientation == context.orientation
            else { return nil }
            workspace.fullSpanViewportRestore = nil
            guard isAnchor, restore.selectedNodeId == selection,
                  let fullSpanOffset = restore.fullSpanOffset,
                  abs(fullSpanOffset - state.viewOffset) < 0.5
            else { return nil }
            return restore
        }
        workspace.fullSpanViewportRestore = isAnchor ? NiriFullSpanViewportRestore(
            columnId: column.id, orientation: context.orientation, offset: state.viewOffset,
            preservesOverscroll: state.preservesGestureOffset, selectedNodeId: selection
        ) : nil
        return nil
    }

    func noteFullSpanViewportOffset(
        for column: NiriContainer, in workspaceId: WorkspaceDescriptor.ID, state: borrowing ViewportState
    ) {
        guard let workspace = states[workspaceId], var restore = workspace.fullSpanViewportRestore,
              restore.columnId == column.id, restore.fullSpanOffset == nil
        else { return }
        restore.fullSpanOffset = state.viewOffset
        workspace.fullSpanViewportRestore = restore
    }

    func discardFullSpanViewportRestore(in workspaceId: WorkspaceDescriptor.ID) {
        states[workspaceId]?.fullSpanViewportRestore = nil
    }

    func restoreFullSpanViewport(
        _ restore: NiriFullSpanViewportRestore, for column: NiriContainer,
        context: NiriInteractionContext, state: inout ViewportState
    ) -> Bool {
        let settings = effectiveSettings(in: context.workspaceId)
        let scale = displayScale(in: context.workspaceId)
        let viewFrame = monitorForWorkspace(context.workspaceId)?.frame
        let edges = viewportEdgeRules(in: context.workspaceId)
        return withProjectedViewport(state: &state, context: context) { columns, projected in
            let activeIndex = projected.activeColumnIndex
            guard columns.indices.contains(activeIndex), columns[activeIndex] === column else { return false }
            let span = context.orientation.settledSpanKeyPath
            let position = projected.containerPosition(
                at: activeIndex, containers: columns, gap: context.gaps, sizeKeyPath: span
            )
            let start = position + restore.offset
            let target: CGFloat
            if restore.preservesOverscroll, let bounds = NiriViewportGeometry(
                gap: context.gaps, viewportSpan: context.primarySpan, orientation: context.orientation,
                edgeOverscroll: settings.edgeOverscroll
            ).overscrollBounds(columns: columns, using: span) {
                projected.preservesGestureOffset = true
                target = start.clamped(to: bounds) - position
            } else {
                projected.preservesGestureOffset = false
                let leading = -context.gaps
                let total = projected.totalSpan(containers: columns, gap: context.gaps, sizeKeyPath: span)
                let trailing = total - context.primarySpan + context.gaps
                target = projected.computeVisibleOffset(
                    containerIndex: activeIndex, containers: columns, context: context,
                    currentViewStart: start.clamped(to: min(leading, trailing) ... max(leading, trailing)),
                    centerMode: settings.centerFocusedColumn,
                    alwaysCenterSingleColumn: settings.alwaysCenterSingleColumn,
                    edges: edges, scale: scale, viewFrame: viewFrame
                )
            }
            projected.animateToOffset(target, motion: context.motion, scale: scale)
            return true
        } ?? false
    }
}
