// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

private struct NiriWindowSlotSizing {
    let size: CGFloat
    let height: WeightedSize
    let windowWidth: WeightedSize

    init(_ window: NiriWindow) {
        size = window.size
        height = window.height
        windowWidth = window.windowWidth
    }

    func apply(to window: NiriWindow) {
        window.size = size
        window.height = height
        window.windowWidth = windowWidth
    }
}

struct NiriTransferredColumn {
    let windows: [NiriWindow]
    let activeIndex: Int
    let sizing: NiriContainerSizingState?
    let displayMode: ColumnDisplay

    init(
        windows: [NiriWindow],
        activeIndex: Int,
        sizing: NiriContainerSizingState?,
        displayMode: ColumnDisplay? = nil
    ) {
        self.windows = windows
        self.activeIndex = activeIndex
        self.sizing = sizing
        self.displayMode = displayMode ?? (windows.count > 1 ? .tabbed : .normal)
    }

    var activeWindow: NiriWindow {
        windows[activeIndex]
    }
}

struct NiriColumnDeparture {
    let index: Int
    let leavesActiveSlot: Bool
    let activeColumnPosition: CGFloat
    let projectedAnchor: NiriProjectedViewportAnchor?
    let context: NiriInteractionContext
}

extension NiriLayoutEngine {
    func beginColumnDeparture(
        at index: Int,
        context: NiriInteractionContext?,
        state: ViewportState
    ) -> NiriColumnDeparture? {
        guard let context else { return nil }
        let snapshot = prepareColumnMutation(context: context)
        let columns = columns(in: context.workspaceId)
        guard columns.indices.contains(index) else { return nil }
        let spanKeyPath = context.orientation.renderedSpanKeyPath
        animateColumnsAroundRemoval(
            columns: columns,
            removedIdx: index,
            activeIdx: state.activeColumnIndex,
            offset: columns[index][keyPath: spanKeyPath] + context.gaps,
            context: context
        )
        return NiriColumnDeparture(
            index: index,
            leavesActiveSlot: index == state.activeColumnIndex,
            activeColumnPosition: state.containerPosition(
                at: state.activeColumnIndex, containers: columns, gap: context.gaps, sizeKeyPath: spanKeyPath
            ),
            projectedAnchor: projectedViewportAnchor(
                state: state, geometry: snapshot.geometry, in: context.workspaceId
            ),
            context: context
        )
    }

    func finishColumnDeparture(_ departure: NiriColumnDeparture?, state: inout ViewportState) {
        guard let departure, departure.leavesActiveSlot else { return }
        let context = departure.context
        state.activatePrevColumnOnRemoval = nil
        state.fullscreenViewportRestore = nil
        guard singleWindowLayoutContext(in: context.workspaceId) == nil,
              let selectedNodeId = state.selectedNodeId,
              let selection = findNode(by: selectedNodeId, in: context.workspaceId)
        else { return }
        ensureSelectionVisible(
            node: selection,
            context: context,
            state: &state,
            fromContainerIndex: departure.index,
            previousActiveContainerPosition: departure.activeColumnPosition,
            previousProjectedAnchor: departure.projectedAnchor
        )
    }

    func insertArrivingColumn(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        guard let root = root(for: workspaceId) else { return }
        let columns = root.columns
        guard !columns.isEmpty else {
            root.appendChild(column)
            return
        }
        let selected = state.selectedNodeId
            .flatMap { findNode(by: $0, in: workspaceId) }
            .flatMap { self.column(of: $0) }
        let neighbour = selected ?? columns[state.activeColumnIndex.clamped(to: 0 ... columns.count - 1)]
        root.insertAfter(column, reference: neighbour)
        if let index = columnIndex(of: column, in: workspaceId), index <= state.activeColumnIndex {
            state.activeColumnIndex += 1
        }
    }

    func animateColumnArrival(
        _ column: NiriContainer,
        context: NiriInteractionContext?,
        state: ViewportState
    ) {
        guard let context,
              projectionExclusions(in: context.workspaceId).isEmpty,
              let index = columnIndex(of: column, in: context.workspaceId)
        else { return }
        animateColumnsForAddition(columnIndex: index, context: context, state: state)
    }

    func detachColumnForTransfer(
        _ column: NiriContainer,
        from workspaceId: WorkspaceDescriptor.ID,
        sourceState: inout ViewportState
    ) -> NiriTransferredColumn? {
        assertSanctionedMutation()
        guard let workspace = states[workspaceId] else { return nil }
        guard let index = columnIndex(of: column, in: workspaceId) else { return nil }
        let windows = column.windowNodes
        guard !windows.isEmpty else { return nil }
        let sizing = containerSizingState(for: column)
        let displayMode = column.displayMode
        let activeIndex = min(column.activeTileIdx, windows.count - 1)
        let wasSingleWindow = singleWindowLayoutContext(in: workspaceId) != nil
        let selection = selectionAfterDetachingColumn(
            at: index, selectedNodeId: sourceState.selectedNodeId, in: workspaceId
        )
        cancelInteractions(for: Set(windows.map(\.id)), in: workspaceId)
        column.detach()
        for window in windows { workspace.unindex(window) }
        adjustActiveColumnIndexAfterRemoval(of: index, in: workspaceId, state: &sourceState)
        clearManualSpanOverridesOnSingleWindowEntry(in: workspaceId, wasSingleWindow: wasSingleWindow)
        sourceState.selectedNodeId = selection
        return NiriTransferredColumn(
            windows: windows,
            activeIndex: activeIndex,
            sizing: sizing,
            displayMode: displayMode
        )
    }

    func detachWindowForTransfer(
        _ window: NiriWindow,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        sourceState: inout ViewportState,
        sourceContext: NiriInteractionContext? = nil
    ) -> NiriContainerSizingState? {
        assertSanctionedMutation()
        guard let sourceWorkspaceState = states[sourceWorkspaceId],
              let sourceColumn = findColumn(containing: window, in: sourceWorkspaceId)
        else {
            return nil
        }

        let wasSingleWindow = singleWindowLayoutContext(in: sourceWorkspaceId) != nil
        let retainedSelection = sourceState.selectedNodeId.flatMap { selectedId in
            selectedId != window.id && findNode(by: selectedId, in: sourceWorkspaceId) != nil ? selectedId : nil
        }
        let fallbackSelection = retainedSelection
            ?? fallbackSelectionOnRemoval(removing: window.id, in: sourceWorkspaceId)

        cancelInteractions(for: Set([window.id]), in: sourceWorkspaceId)
        let sizing = containerSizingState(for: sourceColumn)
        let sourceColumnIndex = columnIndex(of: sourceColumn, in: sourceWorkspaceId)
        let departure = sourceColumn.windowNodes.count == 1
            ? sourceColumnIndex.flatMap { beginColumnDeparture(at: $0, context: sourceContext, state: sourceState) }
            : nil

        sourceColumn.adjustActiveTileIdxForRemoval(of: window)
        window.detach()
        sourceWorkspaceState.unindex(window)

        cleanupEmptyColumn(sourceColumn, in: sourceWorkspaceId, state: &sourceState)
        if let sourceColumnIndex, sourceColumn.parent == nil {
            adjustActiveColumnIndexAfterRemoval(
                of: sourceColumnIndex, in: sourceWorkspaceId, state: &sourceState
            )
        } else if sourceColumn.parent != nil, !sourceColumn.windowNodes.isEmpty {
            updateTabbedColumnVisibility(column: sourceColumn)
        }
        clearManualSpanOverridesOnSingleWindowEntry(in: sourceWorkspaceId, wasSingleWindow: wasSingleWindow)

        sourceState.selectedNodeId = fallbackSelection
        finishColumnDeparture(departure, state: &sourceState)
        return sizing
    }

    func attachTransferredColumn(
        _ transferred: NiriTransferredColumn,
        atDurableColumnIndex durableIndex: Int?,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        let workspaceState = ensureState(for: workspaceId)
        removeStaleNodes(for: transferred.windows, in: workspaceId)
        let root = workspaceState.root
        let column: NiriContainer
        if let claimed = claimEmptyColumnIfWorkspaceEmpty(in: root) {
            column = claimed
        } else {
            column = NiriContainer()
            let columns = root.columns
            if let durableIndex, columns.indices.contains(durableIndex) {
                root.insertBefore(column, reference: columns[durableIndex])
            } else {
                root.appendChild(column)
            }
        }
        initializeNewContainerSizing(column, in: workspaceId, initialState: transferred.sizing)
        for window in transferred.windows {
            column.appendChild(window)
            workspaceState.index(window)
        }
        column.displayMode = transferred.displayMode
        column.setActiveTileIdx(transferred.activeIndex)
        updateTabbedColumnVisibility(column: column)
        state.selectedNodeId = transferred.activeWindow.id
    }

    func attachTransferredWindow(
        _ window: NiriWindow,
        stackedWith target: NiriWindow,
        after: Bool,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        removeStaleNodes(for: [window], in: workspaceId)
        guard let column = findColumn(containing: target, in: workspaceId),
              let targetIndex = column.children.firstIndex(where: { $0 === target })
        else {
            attachTransferredColumn(
                NiriTransferredColumn(windows: [window], activeIndex: 0, sizing: nil, displayMode: .normal),
                atDurableColumnIndex: nil,
                in: workspaceId,
                state: &state
            )
            return
        }
        column.insertChild(window, at: after ? targetIndex + 1 : targetIndex)
        window.size = 1.0
        window.height = .default
        ensureState(for: workspaceId).index(window)
        activateWindow(window.id, in: workspaceId)
        state.selectedNodeId = window.id
    }

    func swapWindowsAcrossWorkspaces(
        _ first: (window: NiriWindow, workspaceId: WorkspaceDescriptor.ID),
        _ second: (window: NiriWindow, workspaceId: WorkspaceDescriptor.ID),
        firstState: inout ViewportState,
        secondState: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard first.window !== second.window,
              let firstWorkspaceState = states[first.workspaceId],
              let secondWorkspaceState = states[second.workspaceId]
        else {
            return
        }
        if first.workspaceId != second.workspaceId {
            removeStaleNodes(for: [second.window], in: first.workspaceId)
            removeStaleNodes(for: [first.window], in: second.workspaceId)
        }
        guard let firstColumn = findColumn(containing: first.window, in: first.workspaceId),
              let secondColumn = findColumn(containing: second.window, in: second.workspaceId),
              let firstIndex = firstColumn.children.firstIndex(where: { $0 === first.window }),
              let secondIndex = secondColumn.children.firstIndex(where: { $0 === second.window })
        else {
            return
        }
        cancelInteractions(for: Set([first.window.id]), in: first.workspaceId)
        cancelInteractions(for: Set([second.window.id]), in: second.workspaceId)
        let firstSlot = NiriWindowSlotSizing(first.window)
        let secondSlot = NiriWindowSlotSizing(second.window)

        if first.workspaceId == second.workspaceId, firstColumn === secondColumn {
            first.window.swapWith(second.window)
        } else {
            first.window.detach()
            firstWorkspaceState.unindex(first.window)
            second.window.detach()
            secondWorkspaceState.unindex(second.window)
            firstColumn.insertChild(second.window, at: firstIndex)
            secondColumn.insertChild(first.window, at: secondIndex)
            firstWorkspaceState.index(second.window)
            secondWorkspaceState.index(first.window)
        }
        firstSlot.apply(to: second.window)
        secondSlot.apply(to: first.window)
        updateTabbedColumnVisibility(column: firstColumn)
        if secondColumn !== firstColumn { updateTabbedColumnVisibility(column: secondColumn) }
        firstState.selectedNodeId = second.window.id
        secondState.selectedNodeId = first.window.id
    }

    func replaceWindowInSlot(
        _ partner: NiriWindow,
        with incoming: [NiriWindow],
        activeIndex: Int,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard let workspaceState = states[workspaceId],
              incoming.indices.contains(activeIndex),
              findColumn(containing: partner, in: workspaceId) != nil
        else {
            return
        }
        removeStaleNodes(for: incoming, excluding: partner, in: workspaceId)
        guard let column = findColumn(containing: partner, in: workspaceId),
              let slotIndex = column.children.firstIndex(where: { $0 === partner })
        else {
            return
        }
        cancelInteractions(for: Set([partner.id]), in: workspaceId)
        let slot = NiriWindowSlotSizing(partner)
        partner.detach()
        workspaceState.unindex(partner)

        for (offset, window) in incoming.enumerated() {
            column.insertChild(window, at: slotIndex + offset)
            workspaceState.index(window)
        }
        if incoming.count == 1 {
            slot.apply(to: incoming[0])
        } else {
            column.displayMode = .tabbed
            column.setActiveTileIdx(slotIndex + activeIndex)
        }
        updateTabbedColumnVisibility(column: column)
        state.selectedNodeId = incoming[activeIndex].id
    }

    private func removeStaleNodes(
        for windows: [NiriWindow],
        excluding excluded: NiriWindow? = nil,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let workspaceState = states[workspaceId] else { return }
        for window in windows {
            if let stale = workspaceState.nodesByToken[window.token],
               stale !== window,
               stale !== excluded
            {
                removeWindow(token: window.token, in: workspaceId)
            }
        }
    }
}
