// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func restoreClearedRuntimeOverrideVisibility(
        visibleMonitorByWorkspace: [WorkspaceDescriptor.ID: Monitor.ID]
    ) -> Bool {
        guard !visibleMonitorByWorkspace.isEmpty else { return false }
        let context = monitorResolutionContext()
        let initialSessions = monitorSessionSnapshots
        let moves = clearedRuntimeOverrideMoves(
            visibleMonitorByWorkspace: visibleMonitorByWorkspace,
            initialSessions: initialSessions,
            context: context
        )
        guard !moves.isEmpty else { return false }

        var sessions = initialSessions
        let managedFocusedWorkspaceId = nativeManagedFocusToken
            .flatMap { windowQueries.entry(for: $0)?.workspaceId }

        vacateClearedRuntimeOverrideSources(moves, in: &sessions)
        placeClearedRuntimeOverrideTargets(
            moves,
            in: &sessions,
            managedFocusedWorkspaceId: managedFocusedWorkspaceId,
            context: context
        )
        fillVacatedClearedRuntimeOverrideSources(
            moves,
            initialSessions: initialSessions,
            in: &sessions,
            context: context
        )

        guard sessions != monitorSessionSnapshots else { return false }
        commitMonitorSessions(sessions)
        return true
    }

    private func clearedRuntimeOverrideMoves(
        visibleMonitorByWorkspace: [WorkspaceDescriptor.ID: Monitor.ID],
        initialSessions: [Monitor.ID: MonitorSession],
        context: MonitorResolutionContext
    ) -> [ClearedOverrideVisibilityMove] {
        var moves: [ClearedOverrideVisibilityMove] = []
        for workspaceId in visibleMonitorByWorkspace.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let sourceMonitorId = visibleMonitorByWorkspace[workspaceId],
                  initialSessions[sourceMonitorId]?.visibleWorkspaceId == workspaceId,
                  let targetMonitorId = effectiveMonitor(for: workspaceId, context: context)?.id,
                  targetMonitorId != sourceMonitorId
            else {
                continue
            }
            moves.append(ClearedOverrideVisibilityMove(
                workspaceId: workspaceId,
                sourceMonitorId: sourceMonitorId,
                targetMonitorId: targetMonitorId
            ))
        }
        return moves
    }

    private func vacateClearedRuntimeOverrideSources(
        _ moves: [ClearedOverrideVisibilityMove],
        in sessions: inout [Monitor.ID: MonitorSession]
    ) {
        for move in moves {
            for monitorId in Array(sessions.keys) where monitorId != move.targetMonitorId {
                guard var session = sessions[monitorId],
                      session.previousVisibleWorkspaceId == move.workspaceId
                else {
                    continue
                }
                session.previousVisibleWorkspaceId = nil
                if session.visibleWorkspaceId == nil {
                    sessions.removeValue(forKey: monitorId)
                } else {
                    sessions[monitorId] = session
                }
            }
            sessions.removeValue(forKey: move.sourceMonitorId)
        }
    }

    private func placeClearedRuntimeOverrideTargets(
        _ moves: [ClearedOverrideVisibilityMove],
        in sessions: inout [Monitor.ID: MonitorSession],
        managedFocusedWorkspaceId: WorkspaceDescriptor.ID?,
        context: MonitorResolutionContext
    ) {
        for move in moves {
            let destinationWorkspaceId = sessions[move.targetMonitorId]?.visibleWorkspaceId
            let destinationIsProtected = destinationWorkspaceId.map {
                move.targetMonitorId == focusSessionSnapshot.interactionMonitorId
                    || $0 == managedFocusedWorkspaceId
                    || $0 == focusSessionSnapshot.pendingManagedFocus.workspaceId
            } ?? false
            guard managedFocusedWorkspaceId == move.workspaceId || !destinationIsProtected else {
                continue
            }
            var targetSession = sessions[move.targetMonitorId] ?? MonitorSession()
            targetSession.previousVisibleWorkspaceId = retainedPreviousVisibleWorkspaceId(
                for: move,
                in: targetSession,
                context: context
            )
            targetSession.visibleWorkspaceId = move.workspaceId
            sessions[move.targetMonitorId] = targetSession
        }
    }

    private func retainedPreviousVisibleWorkspaceId(
        for move: ClearedOverrideVisibilityMove,
        in targetSession: MonitorSession,
        context: MonitorResolutionContext
    ) -> WorkspaceDescriptor.ID? {
        for candidate in [targetSession.visibleWorkspaceId, targetSession.previousVisibleWorkspaceId] {
            if let candidate,
               candidate != move.workspaceId,
               effectiveMonitor(for: candidate, context: context)?.id == move.targetMonitorId
            {
                return candidate
            }
        }
        return nil
    }

    private func fillVacatedClearedRuntimeOverrideSources(
        _ moves: [ClearedOverrideVisibilityMove],
        initialSessions: [Monitor.ID: MonitorSession],
        in sessions: inout [Monitor.ID: MonitorSession],
        context: MonitorResolutionContext
    ) {
        for move in moves where sessions[move.sourceMonitorId]?.visibleWorkspaceId == nil {
            let replacementWorkspaceId = sessionsAwareSourceReplacementWorkspaceId(
                for: move,
                initialSessions: initialSessions,
                sessions: sessions,
                context: context
            )
            if let replacementWorkspaceId {
                sessions[move.sourceMonitorId] = MonitorSession(
                    visibleWorkspaceId: replacementWorkspaceId,
                    previousVisibleWorkspaceId: nil
                )
            } else {
                sessions.removeValue(forKey: move.sourceMonitorId)
            }
        }
    }

    private func sessionsAwareSourceReplacementWorkspaceId(
        for move: ClearedOverrideVisibilityMove,
        initialSessions: [Monitor.ID: MonitorSession],
        sessions: [Monitor.ID: MonitorSession],
        context: MonitorResolutionContext
    ) -> WorkspaceDescriptor.ID? {
        let isEligible: (WorkspaceDescriptor.ID) -> Bool = { workspaceId in
            guard workspaceId != move.workspaceId,
                  self.effectiveMonitor(for: workspaceId, context: context)?.id == move.sourceMonitorId
            else {
                return false
            }
            guard let visibleMonitorId = sessions.first(where: {
                $0.value.visibleWorkspaceId == workspaceId
            })?.key else {
                return true
            }
            return visibleMonitorId == move.sourceMonitorId
        }

        if let priorPreviousWorkspaceId = initialSessions[move.sourceMonitorId]?.previousVisibleWorkspaceId,
           isEligible(priorPreviousWorkspaceId)
        {
            return priorPreviousWorkspaceId
        }
        return sortedWorkspaces().first { isEligible($0.id) }?.id
    }

    func reconcileConfiguredVisibleWorkspaces(notify: Bool = true) {
        var changed = false
        let context = monitorResolutionContext()

        for monitor in context.sortedMonitors {
            let assigned = workspaces(on: monitor.id)
            guard !assigned.isEmpty else {
                if visibleWorkspaceId(on: monitor.id) != nil || previousVisibleWorkspaceId(on: monitor.id) != nil {
                    updateMonitorSession(monitor.id) { session in
                        session.visibleWorkspaceId = nil
                        session.previousVisibleWorkspaceId = nil
                    }
                    changed = true
                }
                continue
            }

            if let currentVisibleId = visibleWorkspaceId(on: monitor.id),
               assigned.contains(where: { $0.id == currentVisibleId })
            {
                continue
            }

            guard let defaultWorkspaceId = assigned.first?.id else { continue }
            if setActiveWorkspaceInternal(
                defaultWorkspaceId,
                on: monitor.id,
                anchorPoint: monitor.workspaceAnchorPoint,
                notify: false,
                context: context
            ) {
                changed = true
            }
        }

        if notify, changed {
            notifySessionStateChanged()
        }
    }

    func ensureVisibleWorkspaces() {
        let currentMonitorIds = Set(monitors.map(\.id))
        let expectedVisibleMonitorIds = expectedVisibleMonitorIds()
        let previousMonitorSessions = monitorSessionSnapshots
        commitMonitorSessions(previousMonitorSessions.filter {
            currentMonitorIds.contains($0.key) && expectedVisibleMonitorIds.contains($0.key)
        })

        let currentVisibleMonitorIds = Set(activeVisibleWorkspaceMap(from: monitorSessionSnapshots).keys)
        if currentVisibleMonitorIds != expectedVisibleMonitorIds {
            rearrangeWorkspacesOnMonitors(previousMonitorSessions: previousMonitorSessions)
        }
    }
}

private struct ClearedOverrideVisibilityMove {
    let workspaceId: WorkspaceDescriptor.ID
    let sourceMonitorId: Monitor.ID
    let targetMonitorId: Monitor.ID
}
