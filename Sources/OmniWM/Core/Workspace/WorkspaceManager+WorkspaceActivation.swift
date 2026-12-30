// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    @discardableResult
    func swapWorkspaces(
        _ workspace1Id: WorkspaceDescriptor.ID,
        on monitor1Id: Monitor.ID,
        with workspace2Id: WorkspaceDescriptor.ID,
        on monitor2Id: Monitor.ID
    ) -> Bool {
        guard workspace1Id != workspace2Id,
              monitor1Id != monitor2Id,
              let monitor1 = monitor(byId: monitor1Id),
              let monitor2 = monitor(byId: monitor2Id)
        else { return false }

        let context = monitorResolutionContext()
        guard resolvedWorkspaceMonitorId(for: workspace1Id, context: context) == monitor1.id,
              resolvedWorkspaceMonitorId(for: workspace2Id, context: context) == monitor2.id,
              let workspace1 = relocatedDescriptor(workspace1Id, to: monitor2, context: context),
              let workspace2 = relocatedDescriptor(workspace2Id, to: monitor1, context: context)
        else { return false }

        let visibleBefore = activeVisibleWorkspaceMap()
        guard !isWorkspaceMonitorMoveUnsafe(
                  workspace1Id,
                  sourceMonitorId: monitor1.id,
                  visibleWorkspaces: visibleBefore
              ),
              !isWorkspaceMonitorMoveUnsafe(
                  workspace2Id,
                  sourceMonitorId: monitor2.id,
                  visibleWorkspaces: visibleBefore
              )
        else { return false }

        let previousPlacement = scriptWorkspaceMoveObserver.map { _ in
            (monitorForWorkspace(workspace1Id), monitorForWorkspace(workspace2Id))
        }
        let nextMonitorSessions = plannedSwappedMonitorSessions(
            workspace1Id: workspace1Id, monitor1Id: monitor1.id,
            workspace2Id: workspace2Id, monitor2Id: monitor2.id
        )
        commitSwappedWorkspaces(
            workspace1: workspace1, target1: monitor2,
            workspace2: workspace2, target2: monitor1,
            monitorSessions: nextMonitorSessions
        )

        noteSwappedWorkspaceInvalidation(
            workspace1Id,
            displaced1: visibleBefore[monitor1.id],
            workspace2Id,
            displaced2: visibleBefore[monitor2.id]
        )
        schedulePersistedWindowRestoreCatalogSave()
        if let previousPlacement {
            publishSwappedWorkspaceMoves(
                (workspace1Id, previousPlacement.0), to: monitor2,
                (workspace2Id, previousPlacement.1), to: monitor1
            )
        }
        notifySessionStateChanged()
        return true
    }

    @inline(__always)
    private func noteSwappedWorkspaceInvalidation(
        _ workspace1Id: WorkspaceDescriptor.ID,
        displaced1: WorkspaceDescriptor.ID?,
        _ workspace2Id: WorkspaceDescriptor.ID,
        displaced2: WorkspaceDescriptor.ID?
    ) {
        var invalidatedWorkspaceIds: Set<WorkspaceDescriptor.ID> = [workspace1Id, workspace2Id]
        if let displaced1 {
            invalidatedWorkspaceIds.insert(displaced1)
        }
        if let displaced2 {
            invalidatedWorkspaceIds.insert(displaced2)
        }
        noteInvalidation(workspaceIds: invalidatedWorkspaceIds, domains: [.workspace, .layout, .focus])
    }

    private func relocatedDescriptor(
        _ workspaceId: WorkspaceDescriptor.ID,
        to targetMonitor: Monitor,
        context: MonitorResolutionContext
    ) -> WorkspaceDescriptor? {
        guard var workspace = descriptor(for: workspaceId) else { return nil }
        let home = homeMonitorId(for: workspaceId, context: context)
        workspace.assignedMonitorPoint = targetMonitor.workspaceAnchorPoint
        workspace.runtimeMonitorOverride = home == targetMonitor.id ? nil : OutputId(from: targetMonitor)
        return workspace
    }

    private func publishSwappedWorkspaceMoves(
        _ first: (WorkspaceDescriptor.ID, Monitor?), to target1: Monitor,
        _ second: (WorkspaceDescriptor.ID, Monitor?), to target2: Monitor
    ) {
        withCatalogObserver(.move) { observer in
            observer.workspaceMoved(first.0, from: first.1, to: ConfigScriptCatalogMonitor(target1), in: self)
            observer.workspaceMoved(second.0, from: second.1, to: ConfigScriptCatalogMonitor(target2), in: self)
        }
    }

    private func plannedSwappedMonitorSessions(
        workspace1Id: WorkspaceDescriptor.ID,
        monitor1Id: Monitor.ID,
        workspace2Id: WorkspaceDescriptor.ID,
        monitor2Id: Monitor.ID
    ) -> [Monitor.ID: MonitorSession] {
        var nextMonitorSessions = monitorSessionSnapshots
        for monitorId in Array(nextMonitorSessions.keys) {
            guard var session = nextMonitorSessions[monitorId],
                  session.previousVisibleWorkspaceId == workspace1Id
                  || session.previousVisibleWorkspaceId == workspace2Id
            else {
                continue
            }
            session.previousVisibleWorkspaceId = nil
            nextMonitorSessions[monitorId] = session.visibleWorkspaceId == nil ? nil : session
        }

        nextMonitorSessions[monitor1Id] = swappedSession(
            existing: nextMonitorSessions[monitor1Id],
            activating: workspace2Id,
            movedOut: workspace1Id
        )
        nextMonitorSessions[monitor2Id] = swappedSession(
            existing: nextMonitorSessions[monitor2Id],
            activating: workspace1Id,
            movedOut: workspace2Id
        )
        return nextMonitorSessions
    }

    private func swappedSession(
        existing: MonitorSession?,
        activating workspaceId: WorkspaceDescriptor.ID,
        movedOut movedWorkspaceId: WorkspaceDescriptor.ID
    ) -> MonitorSession {
        var session = existing ?? MonitorSession()
        if let previous = session.visibleWorkspaceId,
           previous != workspaceId,
           previous != movedWorkspaceId
        {
            session.previousVisibleWorkspaceId = previous
        }
        session.visibleWorkspaceId = workspaceId
        return session
    }

    private func commitSwappedWorkspaces(
        workspace1: WorkspaceDescriptor,
        target1: Monitor,
        workspace2: WorkspaceDescriptor,
        target2: Monitor,
        monitorSessions: [Monitor.ID: MonitorSession]
    ) {
        let workspace1Id = workspace1.id
        let workspace2Id = workspace2.id
        let floatingStates1 = translatedFloatingStates(in: workspace1Id, to: target1)
        let floatingStates2 = translatedFloatingStates(in: workspace2Id, to: target2)

        removeAnimationMotions(for: [workspace1Id, workspace2Id])
        commitWorldEvent(
            .userCommand(
                workspaceId: workspace1Id,
                label: "workspace_monitor_swap",
                source: .command
            ),
            monitors: monitors,
            preMutate: {
                self.workspaceCatalog.storeRelocatedWorkspace(workspace1)
                self.workspaceCatalog.storeRelocatedWorkspace(workspace2)
                self.pendingRuntimeMonitorOverrideClearWorkspaceIds.remove(workspace1Id)
                self.pendingRuntimeMonitorOverrideClearWorkspaceIds.remove(workspace2Id)
                self.applyWorkspaceMonitorRelocations(
                    [
                        WorkspaceMonitorRelocation(
                            workspaceId: workspace1Id,
                            targetMonitor: target1,
                            floatingStates: floatingStates1
                        ),
                        WorkspaceMonitorRelocation(
                            workspaceId: workspace2Id,
                            targetMonitor: target2,
                            floatingStates: floatingStates2
                        )
                    ],
                    sessions: monitorSessions,
                    transferInteraction: false
                )
                if let dwindleEngine = self.dwindleEngine {
                    if dwindleEngine.existingState(for: workspace1Id) != nil {
                        dwindleEngine.invalidateCachedFrames(in: workspace1Id)
                    }
                    if dwindleEngine.existingState(for: workspace2Id) != nil {
                        dwindleEngine.invalidateCachedFrames(in: workspace2Id)
                    }
                }
                self.invalidateWorkspaceProjectionCaches()
            },
            resolvePlan: { plan, _, _ in plan }
        )
    }

    func setActiveWorkspace(
        _ workspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID,
        updateInteractionMonitor: Bool = true
    ) -> Bool {
        guard let monitor = monitor(byId: monitorId) else { return false }
        return setActiveWorkspaceInternal(
            workspaceId,
            on: monitor.id,
            anchorPoint: monitor.workspaceAnchorPoint,
            updateInteractionMonitor: updateInteractionMonitor
        )
    }

    func assignWorkspaceToMonitor(_ workspaceId: WorkspaceDescriptor.ID, monitorId: Monitor.ID) {
        guard let monitor = monitor(byId: monitorId) else { return }
        guard isValidAssignment(workspaceId: workspaceId, monitorId: monitor.id) else { return }
        updateWorkspace(workspaceId) { $0.assignedMonitorPoint = monitor.workspaceAnchorPoint }
    }
}
