// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func setActiveWorkspaceInternal(
        _ workspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID,
        anchorPoint: CGPoint? = nil,
        updateInteractionMonitor: Bool = false,
        notify: Bool = true,
        context: MonitorResolutionContext? = nil,
        drainRuntimeOverrides: Bool? = nil
    ) -> Bool {
        let resolutionContext = context ?? monitorResolutionContext()
        guard isValidAssignment(workspaceId: workspaceId, monitorId: monitorId, context: resolutionContext) else {
            return false
        }
        let effectiveAnchorPoint = anchorPoint ?? monitor(byId: monitorId)?.workspaceAnchorPoint
        let visibleMonitor = monitorIdShowingWorkspace(workspaceId)
        let previousMonitor = context == nil && scriptWorkspaceMoveObserver != nil
            ? monitor(byId: visibleMonitor ?? monitorId)
            : nil
        let previousWorkspaceOnMonitor = visibleWorkspaceId(on: monitorId)
        let sessionUpdate = plannedSessionActivation(
            workspaceId: workspaceId,
            monitorId: monitorId,
            visibleMonitor: visibleMonitor,
            previousWorkspaceOnMonitor: previousWorkspaceOnMonitor,
            replacementContext: context == nil ? resolutionContext : nil
        )
        if sessionUpdate.sessions != monitorSessionSnapshots {
            commitMonitorSessions(sessionUpdate.sessions)
        }

        updateWorkspace(workspaceId) { workspace in
            workspace.assignedMonitorPoint = effectiveAnchorPoint
        }

        let interactionChanged = updateInteractionMonitor
            ? self.updateInteractionMonitor(
                monitorId,
                preservePrevious: true,
                notify: false,
                drainRuntimeOverrides: false
            )
            : false
        if sessionUpdate.visibilityChanged || interactionChanged {
            if let replacement = sessionUpdate.replacementWorkspaceId {
                noteInvalidation(workspaceId: replacement, domains: [.workspace, .layout, .focus])
            }
            invalidateWorkspaceActivation(workspaceId, previous: previousWorkspaceOnMonitor, notify: notify)
        }

        if sessionUpdate.visibilityChanged, context == nil {
            publishCatalogMoves(
                (workspaceId, previousMonitor), to: monitor(byId: monitorId),
                displacing: previousWorkspaceOnMonitor, context: resolutionContext
            )
        }

        let shouldDrainRuntimeOverrides = drainRuntimeOverrides ?? (notify && context == nil)
        if shouldDrainRuntimeOverrides, sessionUpdate.visibilityChanged || interactionChanged {
            drainPendingRuntimeMonitorOverrideClears()
        }
        return true
    }

    private func plannedSessionActivation(
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID,
        visibleMonitor: Monitor.ID?,
        previousWorkspaceOnMonitor: WorkspaceDescriptor.ID?,
        replacementContext: MonitorResolutionContext?
    ) -> SessionActivationPlan {
        var sessions = monitorSessionSnapshots
        scrubPreviousWorkspaceReference(workspaceId, excluding: monitorId, in: &sessions)
        var visibilityChanged = false
        var replacementWorkspaceId: WorkspaceDescriptor.ID?

        if let prevMonitorId = visibleMonitor, prevMonitorId != monitorId {
            replacementWorkspaceId = clearPreviousMonitorSession(
                prevMonitorId,
                movingWorkspaceId: workspaceId,
                replacementContext: replacementContext,
                sessions: &sessions
            )
            if let replacementWorkspaceId {
                scrubPreviousWorkspaceReference(replacementWorkspaceId, excluding: prevMonitorId, in: &sessions)
            }
            visibilityChanged = true
        }

        if previousWorkspaceOnMonitor != workspaceId {
            var targetSession = sessions[monitorId] ?? MonitorSession()
            if let previousWorkspaceOnMonitor {
                targetSession.previousVisibleWorkspaceId = previousWorkspaceOnMonitor
            }
            targetSession.visibleWorkspaceId = workspaceId
            sessions[monitorId] = targetSession
            visibilityChanged = true
        }

        return SessionActivationPlan(
            sessions: sessions,
            visibilityChanged: visibilityChanged,
            replacementWorkspaceId: replacementWorkspaceId
        )
    }

    private func scrubPreviousWorkspaceReference(
        _ workspaceId: WorkspaceDescriptor.ID,
        excluding monitorId: Monitor.ID,
        in sessions: inout [Monitor.ID: MonitorSession]
    ) {
        var matchingMonitorIds: [Monitor.ID] = []
        for (sessionMonitorId, session) in sessions
            where sessionMonitorId != monitorId && session.previousVisibleWorkspaceId == workspaceId
        {
            matchingMonitorIds.append(sessionMonitorId)
        }
        for sessionMonitorId in matchingMonitorIds {
            guard var session = sessions[sessionMonitorId] else { continue }
            session.previousVisibleWorkspaceId = nil
            sessions[sessionMonitorId] = session.visibleWorkspaceId == nil ? nil : session
        }
    }

    private func clearPreviousMonitorSession(
        _ prevMonitorId: Monitor.ID,
        movingWorkspaceId: WorkspaceDescriptor.ID,
        replacementContext: MonitorResolutionContext?,
        sessions: inout [Monitor.ID: MonitorSession]
    ) -> WorkspaceDescriptor.ID? {
        var prevSession = sessions[prevMonitorId] ?? MonitorSession()
        let replacementWorkspaceId = replacementContext.flatMap {
            sourceReplacementWorkspaceId(for: movingWorkspaceId, on: prevMonitorId, context: $0)
        }
        if prevSession.previousVisibleWorkspaceId == movingWorkspaceId
            || (replacementWorkspaceId != nil && prevSession.previousVisibleWorkspaceId == replacementWorkspaceId)
        {
            prevSession.previousVisibleWorkspaceId = nil
        }
        prevSession.visibleWorkspaceId = replacementWorkspaceId
        let isEmpty = prevSession.visibleWorkspaceId == nil && prevSession.previousVisibleWorkspaceId == nil
        sessions[prevMonitorId] = isEmpty ? nil : prevSession
        return replacementWorkspaceId
    }

    private func invalidateWorkspaceActivation(
        _ workspaceId: WorkspaceDescriptor.ID, previous: WorkspaceDescriptor.ID?, notify: Bool
    ) {
        noteInvalidation(workspaceId: workspaceId, domains: [.workspace, .layout, .focus])
        if let previous { noteInvalidation(workspaceId: previous, domains: [.workspace, .layout, .focus]) }
        if notify { notifySessionStateChanged() }
    }
}

private struct SessionActivationPlan {
    let sessions: [Monitor.ID: MonitorSession]
    let visibilityChanged: Bool
    let replacementWorkspaceId: WorkspaceDescriptor.ID?
}
