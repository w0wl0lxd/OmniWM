// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMAutomation
import OmniWMIPC

extension WorkspaceNavigationHandler {
    @discardableResult
    func moveColumnToAdjacentWorkspace(direction: Direction) -> ExternalCommandResult {
        guard let controller,
              let token = controller.workspaceManager.moveCommandToken,
              let entry = controller.workspaceManager.entry(for: token)
        else { return .notFound }
        guard entry.target.hostedMetadata?.role.parent == nil else { return .attachedWindow }
        if entry.mode == .floating { return moveWindowToAdjacentWorkspace(direction: direction) }

        saveNiriViewportState(for: entry.workspaceId)
        guard case let .changed(mutation) = moveColumnToAdjacentWorkspace(
            containing: WindowHandle(id: token),
            direction: direction
        ) else { return .noChange }

        finishWorkspaceMove(mutation)
        return .executed
    }

    @discardableResult
    func moveColumnToWorkspaceByIndex(index: Int) -> ExternalCommandResult {
        guard index >= 0, index < Int.max,
              let rawWorkspaceID = WorkspaceIDPolicy.rawID(from: index + 1)
        else { return .invalidArguments }
        return moveColumnToWorkspace(rawWorkspaceID: rawWorkspaceID)
    }

    @discardableResult
    func moveColumnToWorkspace(rawWorkspaceID: String) -> ExternalCommandResult {
        guard let controller,
              let token = controller.workspaceManager.moveCommandToken,
              let entry = controller.workspaceManager.entry(for: token),
              let targetWorkspaceId = controller.workspaceManager.workspaceId(
                  for: rawWorkspaceID,
                  createIfMissing: false
              )
        else { return .notFound }
        guard entry.target.hostedMetadata?.role.parent == nil else { return .attachedWindow }
        guard entry.workspaceId != targetWorkspaceId else { return .noChange }
        if entry.mode == .floating { return moveFocusedWindow(toRawWorkspaceID: rawWorkspaceID) }
        guard controller.workspaceManager.activeLayoutKind(for: targetWorkspaceId) == .niri else {
            return .ignoredLayoutMismatch
        }

        saveNiriViewportState(for: entry.workspaceId)
        guard case let .changed(mutation) = moveColumn(
            containing: WindowHandle(id: token),
            toWorkspaceId: targetWorkspaceId
        ) else { return .notFound }

        finishWorkspaceMove(mutation)
        return .executed
    }

    func moveColumn(
        containing handle: WindowHandle,
        toWorkspaceId targetWorkspaceId: WorkspaceDescriptor.ID
    ) -> StructuralMutationOutcome {
        guard let controller,
              let engine = controller.niriEngine,
              !controller.workspaceManager.isWindowSuppressedByMacOS(handle.id),
              let sourceWorkspaceId = controller.workspaceManager.workspace(for: handle.id),
              sourceWorkspaceId != targetWorkspaceId,
              controller.workspaceManager.activeLayoutKind(for: sourceWorkspaceId) == .niri,
              controller.workspaceManager.activeLayoutKind(for: targetWorkspaceId) == .niri,
              let targetMonitor = controller.workspaceManager.monitorForWorkspace(targetWorkspaceId),
              let windowNode = engine.findNode(for: handle, in: sourceWorkspaceId),
              let column = engine.findColumn(containing: windowNode, in: sourceWorkspaceId)
        else {
            return .unchanged
        }

        let movedTokens = column.windowNodes.map(\.token)
        let targetWorkingFrame = controller.niriWorkingFrame(for: targetMonitor)
        let gaps = controller.innerGap(for: targetMonitor)
        let motion = controller.motionPolicy.snapshot()
        let orientation = controller.settings.monitors.effectiveOrientation(for: targetMonitor)
        let transfer = ColumnTransferLayout(
            column: column,
            selectedWindow: windowNode,
            sourceWorkspaceId: sourceWorkspaceId,
            target: NiriInteractionContext(
                workspaceId: targetWorkspaceId,
                motion: motion,
                workingFrame: targetWorkingFrame,
                gaps: gaps,
                orientation: orientation
            ),
            movedTokens: movedTokens
        )
        guard let result = applyColumnTransfer(transfer, engine: engine, controller: controller)
        else { return .unchanged }

        return completeColumnTransfer(
            handle,
            from: sourceWorkspaceId,
            to: targetWorkspaceId,
            sourceFocusNodeId: result.newFocusNodeId
        )
    }

    func moveColumn(
        containing handle: WindowHandle,
        toWorkspaceIndex index: Int
    ) -> StructuralMutationOutcome {
        guard let controller,
              index >= 0, index < Int.max,
              let rawWorkspaceId = WorkspaceIDPolicy.rawID(from: index + 1),
              let targetWorkspaceId = controller.workspaceManager.workspaceId(
                  for: rawWorkspaceId,
                  createIfMissing: false
              )
        else {
            return .unchanged
        }
        return moveColumn(containing: handle, toWorkspaceId: targetWorkspaceId)
    }

    func moveColumnToAdjacentWorkspace(
        containing handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        guard direction == .up || direction == .down,
              let controller,
              let sourceWorkspaceId = controller.workspaceManager.workspace(for: handle.id),
              controller.workspaceManager.activeLayoutKind(for: sourceWorkspaceId) == .niri,
              let sourceNode = controller.niriEngine?.findNode(for: handle, in: sourceWorkspaceId),
              controller.niriEngine?.findColumn(containing: sourceNode, in: sourceWorkspaceId) != nil,
              let sourceMonitorId = controller.workspaceManager.monitorId(for: sourceWorkspaceId),
              let targetWorkspace = resolveOrCreateAdjacentWorkspace(
                  from: sourceWorkspaceId,
                  direction: direction,
                  on: sourceMonitorId,
                  requiredLayoutKind: .niri
              )
        else {
            return .unchanged
        }
        return moveColumn(containing: handle, toWorkspaceId: targetWorkspace.id)
    }

    private func completeColumnTransfer(
        _ handle: WindowHandle,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to targetWorkspaceId: WorkspaceDescriptor.ID,
        sourceFocusNodeId: NodeId?
    ) -> StructuralMutationOutcome {
        guard let controller else { return .unchanged }
        recordLayoutOperation(.columnMovedToWorkspace(to: targetWorkspaceId), in: sourceWorkspaceId)
        applySessionPatch(workspaceId: targetWorkspaceId, rememberedFocusToken: handle.id)
        controller.recoverSourceFocusAfterMove(
            in: sourceWorkspaceId,
            preferredNodeId: sourceFocusNodeId
        )

        let targetState = controller.workspaceManager.niriViewportState(for: targetWorkspaceId)
        return .changed(
            StructuralMutation(
                sourceWorkspaceId: sourceWorkspaceId,
                destinationWorkspaceId: targetWorkspaceId,
                selectedHandle: handle,
                scrollWorkspaceId: targetState.hasPendingOffsetAnimation ? targetWorkspaceId : nil
            )
        )
    }

    private struct ColumnTransferLayout {
        let column: NiriContainer
        let selectedWindow: NiriWindow
        let sourceWorkspaceId: WorkspaceDescriptor.ID
        let target: NiriInteractionContext
        let movedTokens: [WindowToken]
    }

    private func applyColumnTransfer(
        _ transfer: ColumnTransferLayout,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> NiriLayoutEngine.WorkspaceMoveResult? {
        return controller.workspaceManager.withBatchedWorkspaceMove(
            sourceWorkspaceId: transfer.sourceWorkspaceId,
            targetWorkspaceId: transfer.target.workspaceId,
            { sourceState, targetState in
                guard let moveResult = engine.moveColumnToWorkspace(
                    transfer.column,
                    from: transfer.sourceWorkspaceId,
                    to: NiriWorkspaceDestination(
                        workspaceId: transfer.target.workspaceId,
                        orientation: transfer.target.orientation
                    ),
                    sourceState: &sourceState,
                    targetState: &targetState,
                    sourceContext: transferSourceContext(for: transfer.sourceWorkspaceId, controller: controller),
                    targetContext: transferTargetContext(for: transfer.target.workspaceId, controller: controller)
                ) else { return nil }
                engine.activateWindow(transfer.selectedWindow.id, in: transfer.target.workspaceId)
                targetState.selectedNodeId = transfer.selectedWindow.id
                engine.ensureSelectionVisible(
                    node: transfer.selectedWindow,
                    context: transfer.target,
                    state: &targetState
                )
                return (moveResult, transfer.movedTokens)
            }
        )
    }
}
