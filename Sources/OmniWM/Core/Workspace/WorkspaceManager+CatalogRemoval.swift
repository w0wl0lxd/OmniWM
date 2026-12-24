// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func renameRenumberedWorkspaces() -> Bool {
        let previousNames = appliedWorkspaceNamesByRowID
        let rows = Dictionary(grouping: settings.workspaces.configurations, by: \.id)
        appliedWorkspaceNamesByRowID = rows.compactMapValues { $0.count == 1 ? $0[0].name : nil }

        var renames: [WorkspaceDescriptor.ID: String] = [:]
        for (rowID, name) in appliedWorkspaceNamesByRowID {
            guard let previousName = previousNames[rowID], previousName != name,
                  let workspaceId = workspaceCatalog.workspaceId(named: previousName)
            else { continue }
            renames[workspaceId] = name
        }
        while let (blockedId, _) = renames.first(where: { _, name in
            guard let owner = workspaceCatalog.workspaceId(named: name), renames[owner] == nil else { return false }
            return windowQueries.windowCount(in: owner) != 0
        }) {
            renames[blockedId] = nil
        }
        guard !renames.isEmpty else { return false }

        let replacedIds = renames.values.compactMap { workspaceCatalog.workspaceId(named: $0) }
            .filter { renames[$0] == nil }
        for (workspaceId, name) in renames {
            guard var workspace = workspaceCatalog.descriptor(for: workspaceId) else { continue }
            workspace.name = name
            workspaceCatalog.storeDescriptor(workspace)
        }
        invalidateWorkspaceProjectionCaches()
        noteInvalidation(workspaceIds: Set(renames.keys), domains: [.workspace, .layout])
        removeWorkspaces(replacedIds)
        settings.reconcileDynamicHotkeys()
        schedulePersistedWindowRestoreCatalogSave()
        return true
    }

    func synchronizeConfiguredWorkspaces() {
        let configuredNames = configuredWorkspaceNames()
        let configuredSet = Set(configuredNames)

        for name in configuredNames {
            _ = workspaceId(for: name, createIfMissing: true)
        }

        let toRemove = workspaceCatalog.descriptors.compactMap { workspaceId, workspace -> WorkspaceDescriptor.ID? in
            guard !configuredSet.contains(workspace.name) else { return nil }
            guard windowQueries.windows(in: workspaceId).isEmpty else { return nil }
            return workspaceId
        }
        removeWorkspaces(toRemove)
    }

    func removeWorkspaces(_ ids: [WorkspaceDescriptor.ID]) {
        guard !ids.isEmpty else { return }
        guard let observer = scriptWorkspaceRemovalObserver else {
            removeCatalogEntries(ids, unique: Set(ids))
            return
        }
        var unique = Set<WorkspaceDescriptor.ID>(minimumCapacity: ids.count)
        var removed = ConfigScriptWorkspaceRemovals()
        for id in ids where unique.insert(id).inserted {
            guard let name = workspaceCatalog.name(for: id) else { continue }
            removed.append(id: id, name: name, in: self)
        }
        removeCatalogEntries(ids, unique: unique)
        removed.publish(to: observer, in: self)
    }

    private func removeCatalogEntries(_ ids: [WorkspaceDescriptor.ID], unique toRemove: Set<WorkspaceDescriptor.ID>) {
        for id in toRemove {
            noteInvalidation(workspaceId: id, domains: [.workspace, .layout, .focus])
        }
        let rememberedIds = toRemove.filter {
            focusSessionSnapshot.lastTiledFocusedByWorkspace[$0] != nil
                || focusSessionSnapshot.lastFloatingFocusedByWorkspace[$0] != nil
                || focusSessionSnapshot.lastFocusedByWorkspace[$0] != nil
        }
        if !rememberedIds.isEmpty {
            recordReconcileEvent(.focusForgotten(workspaceIds: rememberedIds, source: .workspaceManager))
        }
        let viewportIds = toRemove.filter { recordedViewportStates[$0] != nil }
        if !viewportIds.isEmpty {
            recordReconcileEvent(.viewportForgotten(workspaceIds: viewportIds, source: .workspaceManager))
        }
        workspaceCatalog.removeDescriptors(ids)
        pendingRuntimeMonitorOverrideClearWorkspaceIds.subtract(toRemove)
        withEngineMutationScope(label: "workspace_removed_engine_cleanup", source: .workspaceManager) {
            for id in toRemove {
                niriEngine?.removeWorkspaceState(id)
                dwindleEngine?.removeLayout(for: id)
            }
        }
        removeWorkspaceRuntimeState(for: ids)

        workspaceCatalog.finishRemovingDescriptors(toRemove)
        invalidateWorkspaceProjectionCaches()

        for monitorId in monitorSessionSnapshots.keys {
            updateMonitorSession(monitorId) { session in
                if let visibleWorkspaceId = session.visibleWorkspaceId,
                   toRemove.contains(visibleWorkspaceId)
                {
                    session.visibleWorkspaceId = nil
                }
                if let previousVisibleWorkspaceId = session.previousVisibleWorkspaceId,
                   toRemove.contains(previousVisibleWorkspaceId)
                {
                    session.previousVisibleWorkspaceId = nil
                }
            }
        }
        reconcileConfiguredVisibleWorkspaces()
        settings.reconcileDynamicHotkeys()
    }
}
