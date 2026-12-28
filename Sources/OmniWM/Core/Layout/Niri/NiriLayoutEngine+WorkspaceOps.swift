// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

enum NiriColumnPlacement: Equatable, Sendable {
    case append
    case position(Int)
}

extension NiriLayoutEngine {
    func insertColumn(
        _ column: NiriContainer,
        at placement: NiriColumnPlacement,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let root = root(for: workspaceId) else { return }
        if case let .position(position) = placement {
            let projected = projectedColumns(in: workspaceId)
            if projected.indices.contains(position) {
                root.insertChild(column, at: projected[position].durableIndex)
                return
            }
        }
        root.appendChild(column)
    }

    struct WorkspaceMoveResult {
        let newFocusNodeId: NodeId?

        let movedToken: WindowToken?

        let targetWorkspaceId: WorkspaceDescriptor.ID
    }

    func moveWindowToWorkspace(
        _ window: NiriWindow,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to targetWorkspaceId: WorkspaceDescriptor.ID,
        placement: NiriColumnPlacement? = nil,
        sourceState: inout ViewportState,
        targetState: inout ViewportState,
        sourceContext: NiriInteractionContext? = nil,
        targetContext: NiriInteractionContext? = nil
    ) -> WorkspaceMoveResult? {
        assertSanctionedMutation()
        guard sourceWorkspaceId != targetWorkspaceId,
              states[sourceWorkspaceId] != nil,
              findColumn(containing: window, in: sourceWorkspaceId) != nil
        else {
            return nil
        }

        let targetWorkspaceState = ensureState(for: targetWorkspaceId)
        if targetWorkspaceState.nodesByToken[window.token] != nil {
            removeWindow(token: window.token, in: targetWorkspaceId)
        }
        precondition(targetWorkspaceState.nodesByToken[window.token] == nil)

        guard let sizing = detachWindowForTransfer(
            window, from: sourceWorkspaceId, sourceState: &sourceState, sourceContext: sourceContext
        ) else {
            return nil
        }

        let targetColumn: NiriContainer
        if let existingColumn = claimEmptyColumnIfWorkspaceEmpty(in: targetWorkspaceState.root) {
            targetColumn = existingColumn
        } else {
            let newColumn = NiriContainer()
            if let placement {
                insertColumn(newColumn, at: placement, in: targetWorkspaceId)
            } else {
                insertArrivingColumn(newColumn, in: targetWorkspaceId, state: &targetState)
            }
            targetColumn = newColumn
        }
        initializeNewContainerSizing(targetColumn, in: targetWorkspaceId, initialState: sizing)
        targetColumn.appendChild(window)
        targetWorkspaceState.index(window)
        if placement == nil {
            animateColumnArrival(targetColumn, context: targetContext, state: targetState)
        }

        targetState.selectedNodeId = window.id

        return WorkspaceMoveResult(
            newFocusNodeId: sourceState.selectedNodeId,
            movedToken: window.token,
            targetWorkspaceId: targetWorkspaceId
        )
    }

    func moveColumnToWorkspace(
        _ column: NiriContainer,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to destination: NiriWorkspaceDestination,
        sourceState: inout ViewportState,
        targetState: inout ViewportState,
        sourceContext: NiriInteractionContext? = nil,
        targetContext: NiriInteractionContext? = nil
    ) -> WorkspaceMoveResult? {
        let targetWorkspaceId = destination.workspaceId
        assertSanctionedMutation()
        guard sourceWorkspaceId != targetWorkspaceId else { return nil }

        guard let sourceWorkspaceState = states[sourceWorkspaceId],
              let sourceColumnIndex = columnIndex(of: column, in: sourceWorkspaceId)
        else {
            return nil
        }

        let wasSingleWindow = singleWindowLayoutContext(in: sourceWorkspaceId) != nil
        let targetWorkspaceState = ensureState(for: targetWorkspaceId)
        let targetRoot = targetWorkspaceState.root
        let movedWindows = column.windowNodes

        for window in movedWindows where targetWorkspaceState.nodesByToken[window.token] != nil {
            removeWindow(token: window.token, in: targetWorkspaceId)
        }
        precondition(movedWindows.allSatisfy { targetWorkspaceState.nodesByToken[$0.token] == nil })

        removeEmptyColumnsIfWorkspaceEmpty(in: targetRoot)

        let sourceSelection = selectionAfterDetachingColumn(
            at: sourceColumnIndex, selectedNodeId: sourceState.selectedNodeId, in: sourceWorkspaceId
        )

        cancelInteractions(for: Set(movedWindows.map(\.id)), in: sourceWorkspaceId)

        let departure = beginColumnDeparture(at: sourceColumnIndex, context: sourceContext, state: sourceState)
        column.detach()
        adjustActiveColumnIndexAfterRemoval(
            of: sourceColumnIndex, in: sourceWorkspaceId, state: &sourceState
        )
        insertArrivingColumn(column, in: targetWorkspaceId, state: &targetState)
        column.invalidateCachedPrimarySpan(orientation: .horizontal)
        column.invalidateCachedPrimarySpan(orientation: .vertical)
        animateColumnArrival(column, context: targetContext, state: targetState)

        for window in movedWindows {
            sourceWorkspaceState.unindex(window)
            targetWorkspaceState.index(window)
        }
        clearManualSpanOverridesOnSingleWindowEntry(in: sourceWorkspaceId, wasSingleWindow: wasSingleWindow)

        sourceState.selectedNodeId = sourceSelection
        finishColumnDeparture(departure, state: &sourceState)

        let activeWindow = column.activeWindow ?? movedWindows.first
        targetState.selectedNodeId = activeWindow?.id

        return WorkspaceMoveResult(
            newFocusNodeId: sourceSelection,
            movedToken: activeWindow?.token,
            targetWorkspaceId: targetWorkspaceId
        )
    }

    func adjustActiveColumnIndexAfterRemoval(
        of removedIndex: Int,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        if removedIndex < state.activeColumnIndex {
            state.activeColumnIndex -= 1
        }
        let remaining = columns(in: workspaceId).count
        state.activeColumnIndex = remaining == 0 ? 0 : min(state.activeColumnIndex, remaining - 1)
    }

    func removeWorkspaceState(_ workspaceId: WorkspaceDescriptor.ID) {
        assertSanctionedMutation()
        cancelInteractions(in: workspaceId)
        for niriMonitor in monitors.values {
            niriMonitor.workspaceRoots.removeValue(forKey: workspaceId)
        }
        if states.removeValue(forKey: workspaceId)?.fullSpanViewportRestore != nil {
            fullSpanViewportRestoreCount -= 1
        }
        excludedTokensByWorkspace.removeValue(forKey: workspaceId)
        widthPresetRecheckWorkspaces.remove(workspaceId)
        if !initialPlacements.isEmpty {
            initialPlacements = initialPlacements.filter { $0.value.workspaceId != workspaceId }
        }
    }
}
