// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension WorkspaceNavigationHandler {
    // Sends the whole focused Niri column to the active workspace of the adjacent monitor.
    // The focus policy follows the same "follow window to monitor" setting as a window move.
    func moveColumnToMonitor(direction: Direction) {
        guard let controller else { return }
        guard let token = controller.workspaceManager.selectedManagedToken else { return }
        guard let sourceWorkspaceId = controller.workspaceManager.workspace(for: token) else { return }

        saveNiriViewportState(for: sourceWorkspaceId)
        guard case let .changed(mutation) = moveColumnToMonitor(
            containing: WindowHandle(id: token),
            direction: direction
        ) else { return }

        finishWorkspaceMove(mutation, focusPolicy: .configured)
    }

    func moveColumnToMonitor(
        containing handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        guard let controller,
              let sourceWorkspaceId = controller.workspaceManager.workspace(for: handle.id),
              let sourceMonitor = controller.workspaceManager.monitorForWorkspace(sourceWorkspaceId),
              let targetMonitor = controller.workspaceManager.adjacentMonitor(
                  from: sourceMonitor.id,
                  direction: direction
              ),
              let targetWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: targetMonitor.id)
        else {
            return .unchanged
        }
        return moveColumn(containing: handle, toWorkspaceId: targetWorkspace.id)
    }
}
