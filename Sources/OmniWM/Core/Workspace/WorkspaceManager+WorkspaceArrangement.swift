// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func rearrangeWorkspacesOnMonitors(
        previousMonitorSessions: [Monitor.ID: MonitorSession]
    ) {
        let context = monitorResolutionContext()
        let oldForward = activeVisibleWorkspaceMap(from: previousMonitorSessions)
        var oldMonitorById: [Monitor.ID: Monitor] = [:]

        for monitor in monitors {
            oldMonitorById[monitor.id] = monitor
        }
        let visibleSnapshots = oldForward.compactMap { monitorId, workspaceId -> WorkspaceRestoreSnapshot? in
            guard let monitor = oldMonitorById[monitorId] else { return nil }
            return WorkspaceRestoreSnapshot(
                monitor: MonitorRestoreKey(monitor: monitor),
                workspaceId: workspaceId
            )
        }
        let restoredAssignments = resolveWorkspaceRestoreAssignments(
            snapshots: visibleSnapshots,
            monitors: monitors,
            workspaceExists: { descriptor(for: $0) != nil }
        )

        let plan = plannedRearrangedSessions(
            restoredAssignments: restoredAssignments,
            previousMonitorSessions: previousMonitorSessions,
            context: context
        )
        let sessionsChanged = plan.sessions != monitorSessionSnapshots
        commitMonitorSessions(plan.sessions)
        for (workspaceId, anchorPoint) in plan.anchorUpdates {
            updateWorkspace(workspaceId) { workspace in
                workspace.assignedMonitorPoint = anchorPoint
            }
        }
        if !plan.invalidatedWorkspaceIds.isEmpty {
            noteInvalidation(workspaceIds: plan.invalidatedWorkspaceIds, domains: [.workspace, .layout, .focus])
        }
        if sessionsChanged || !plan.invalidatedWorkspaceIds.isEmpty {
            drainPendingRuntimeMonitorOverrideClears()
        }

        notifySessionStateChanged()
    }

    private func plannedRearrangedSessions(
        restoredAssignments: [Monitor.ID: WorkspaceDescriptor.ID],
        previousMonitorSessions: [Monitor.ID: MonitorSession],
        context: MonitorResolutionContext
    ) -> RearrangedSessionsPlan {
        var assignedByMonitor: [Monitor.ID: [WorkspaceDescriptor.ID]] = [:]
        for workspace in sortedWorkspaces() {
            guard let targetMonitorId = effectiveMonitor(
                for: workspace.id,
                context: context,
                visibleMonitorId: nil
            )?.id else {
                continue
            }
            assignedByMonitor[targetMonitorId, default: []].append(workspace.id)
        }

        var nextSessions: [Monitor.ID: MonitorSession] = [:]
        var claimedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        var anchorUpdates: [(WorkspaceDescriptor.ID, CGPoint)] = []
        var invalidatedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []

        for newMonitor in context.sortedMonitors {
            let assigned = assignedByMonitor[newMonitor.id] ?? []
            let selected = selectRearrangedWorkspace(
                restored: restoredAssignments[newMonitor.id],
                assigned: assigned,
                claimed: &claimedWorkspaceIds
            )
            let priorSession = previousMonitorSessions[newMonitor.id] ?? monitorSessionSnapshots[newMonitor.id]
            let preservedPrevious = preservedPreviousWorkspace(
                priorSession: priorSession,
                selected: selected,
                assigned: assigned
            )
            if selected != nil || preservedPrevious != nil {
                nextSessions[newMonitor.id] = MonitorSession(
                    visibleWorkspaceId: selected,
                    previousVisibleWorkspaceId: preservedPrevious
                )
            }
            if let selected {
                anchorUpdates.append((selected, newMonitor.workspaceAnchorPoint))
                if priorSession?.visibleWorkspaceId != selected {
                    invalidatedWorkspaceIds.insert(selected)
                    if let priorVisible = priorSession?.visibleWorkspaceId {
                        invalidatedWorkspaceIds.insert(priorVisible)
                    }
                }
            }
        }

        return RearrangedSessionsPlan(
            sessions: nextSessions,
            anchorUpdates: anchorUpdates,
            invalidatedWorkspaceIds: invalidatedWorkspaceIds
        )
    }

    private func selectRearrangedWorkspace(
        restored: WorkspaceDescriptor.ID?,
        assigned: [WorkspaceDescriptor.ID],
        claimed: inout Set<WorkspaceDescriptor.ID>
    ) -> WorkspaceDescriptor.ID? {
        if let restored, assigned.contains(restored), claimed.insert(restored).inserted {
            return restored
        }
        return assigned.first(where: { claimed.insert($0).inserted })
    }

    private func preservedPreviousWorkspace(
        priorSession: MonitorSession?,
        selected: WorkspaceDescriptor.ID?,
        assigned: [WorkspaceDescriptor.ID]
    ) -> WorkspaceDescriptor.ID? {
        let candidate = if let priorVisible = priorSession?.visibleWorkspaceId, priorVisible != selected {
            priorVisible
        } else {
            priorSession?.previousVisibleWorkspaceId
        }
        guard let candidate, candidate != selected, assigned.contains(candidate) else { return nil }
        return candidate
    }

    func defaultVisibleWorkspaceId(on monitorId: Monitor.ID) -> WorkspaceDescriptor.ID? {
        let assigned = workspaces(on: monitorId)
        guard !assigned.isEmpty else { return nil }
        return assigned.first?.id
    }

    func expectedVisibleMonitorIds() -> Set<Monitor.ID> {
        Set(monitors.compactMap { monitor in
            defaultVisibleWorkspaceId(on: monitor.id) == nil ? nil : monitor.id
        })
    }

    func sourceReplacementWorkspaceId(
        for movedWorkspaceId: WorkspaceDescriptor.ID,
        on sourceMonitorId: Monitor.ID,
        context: MonitorResolutionContext
    ) -> WorkspaceDescriptor.ID? {
        let isEligible: (WorkspaceDescriptor.ID) -> Bool = { workspaceId in
            guard workspaceId != movedWorkspaceId,
                  self.effectiveMonitor(for: workspaceId, context: context)?.id == sourceMonitorId
            else {
                return false
            }
            guard let visibleMonitorId = self.monitorIdShowingWorkspace(workspaceId) else {
                return true
            }
            return visibleMonitorId == sourceMonitorId
        }

        if let previousWorkspaceId = previousVisibleWorkspaceId(on: sourceMonitorId),
           isEligible(previousWorkspaceId)
        {
            return previousWorkspaceId
        }
        return sortedWorkspaces().first { isEligible($0.id) }?.id
    }
}

private struct RearrangedSessionsPlan {
    let sessions: [Monitor.ID: MonitorSession]
    let anchorUpdates: [(WorkspaceDescriptor.ID, CGPoint)]
    let invalidatedWorkspaceIds: Set<WorkspaceDescriptor.ID>
}
