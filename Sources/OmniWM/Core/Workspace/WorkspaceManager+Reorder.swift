// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WorkspaceManager {
    // Order follows the numeric workspace ID, so a reorder swaps the IDs of two neighbours.
    @discardableResult
    func reorderWorkspace(_ workspaceId: WorkspaceDescriptor.ID, by offset: Int) -> WorkspaceDescriptor.ID? {
        guard offset != 0, let monitorId = monitorId(for: workspaceId) else { return nil }
        let ordered = workspaces(on: monitorId)
        guard let index = ordered.firstIndex(where: { $0.id == workspaceId }) else { return nil }
        let targetIndex = index + offset
        guard ordered.indices.contains(targetIndex) else { return nil }
        let neighbour = ordered[targetIndex]
        guard canExchangeWorkspaceIDs(ordered[index], neighbour),
              workspaceCatalog.swapNames(workspaceId, neighbour.id)
        else { return nil }
        invalidateWorkspaceProjectionCaches()
        noteInvalidation(workspaceIds: [workspaceId, neighbour.id], domains: [.workspace, .layout])
        schedulePersistedWindowRestoreCatalogSave()
        return neighbour.id
    }

    private func canExchangeWorkspaceIDs(_ first: WorkspaceDescriptor, _ second: WorkspaceDescriptor) -> Bool {
        let configurations = settings.workspaces.configurations
        let firstAssignment = configurations.first { $0.name == first.name }?.monitorAssignment
        let secondAssignment = configurations.first { $0.name == second.name }?.monitorAssignment
        return firstAssignment == secondAssignment
            && settings.workspaces.layoutType(for: first.name) == settings.workspaces.layoutType(for: second.name)
    }
}
