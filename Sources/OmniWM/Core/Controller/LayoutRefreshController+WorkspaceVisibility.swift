// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension LayoutRefreshController {
    func hideInactiveWorkspacesSync() {
        guard let controller else { return }
        var activeWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        for monitor in controller.workspaceManager.monitors {
            if let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id) {
                activeWorkspaceIds.insert(workspace.id)
            }
        }
        hideInactiveWorkspaces(activeWorkspaceIds: activeWorkspaceIds)
    }

    private func workspaceEntriesSnapshot(
        on controller: WMController
    ) -> [(workspace: WorkspaceDescriptor, entries: [WindowState])] {
        controller.workspaceManager.workspaces.map { workspace in
            (workspace, controller.workspaceManager.entries(in: workspace.id))
        }
    }

    func rebuildInactiveWorkspaceWindowSet(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) {
        guard let controller else { return }
        var allEntries: [(workspaceId: WorkspaceDescriptor.ID, windowId: Int)] = []
        for workspace in controller.workspaceManager.workspaces {
            controller.workspaceManager.windowQueries.forEachToken(in: workspace.id) { token in
                guard controller.workspaceManager.entry(for: token)?.axRef != nil else { return }
                allEntries.append((workspace.id, token.windowId))
            }
        }
        controller.axManager.updateInactiveWorkspaceWindows(
            allEntries: allEntries,
            activeWorkspaceIds: activeWorkspaceIds,
            nativeInactiveWindowIds: nativeInactiveWindowIds()
        )
    }

    private func nativeInactiveWindowIds() -> Set<Int> {
        guard let controller else { return [] }
        let topology = controller.workspaceManager.spaceTopology
        guard topology.isPopulated else { return [] }
        var result: Set<Int> = []
        controller.workspaceManager.windowQueries.forEachToken { token in
            if topology.isWindowOnKnownInactiveSpace(token.windowId) {
                result.insert(token.windowId)
            }
        }
        return result
    }

    private func isWindowOnKnownInactiveNativeSpace(_ windowId: Int) -> Bool {
        controller?.workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(windowId) ?? false
    }

    @discardableResult
    func restoreWorkspaceInactiveFloatingWindows(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) -> Int {
        guard let controller else { return 0 }
        var frameUpdates: [AXFrameApplicationTarget] = []
        var restoredHiddenStatesByToken: [WindowToken: HiddenState] = [:]
        var skyLightTargets: [SkyLightPositionTarget] = []
        var restoredCount = 0
        var visibleJobs: [(pid: pid_t, windowId: Int)] = []

        for workspaceId in activeWorkspaceIds {
            guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else { continue }
            for entry in controller.workspaceManager.floatingEntries(in: workspaceId) {
                guard let hiddenState = controller.workspaceManager.hiddenState(for: entry.token),
                      let frame = workspaceInactiveFloatingRestoreFrame(for: entry, monitor: monitor)
                else { continue }
                controller.workspaceManager.setHiddenState(nil, for: entry.token)
                restoredCount += 1
                guard let axRef = entry.axRef else {
                    controller.shellAppWindowManager.setFrame(frame, for: entry.token)
                    controller.shellAppWindowManager.setHidden(false, for: entry.token)
                    continue
                }
                restoredHiddenStatesByToken[entry.token] = hiddenState
                visibleJobs.append((entry.pid, entry.windowId))
                skyLightTargets.append(SkyLightPositionTarget(token: entry.token, frame: frame))
                controller.axManager.markWindowActive(entry.windowId)
                controller.axManager.forceApplyNextFrame(for: entry.windowId)
                frameUpdates.append(.init(pid: entry.pid, window: axRef, frame: frame))
            }
        }

        if !visibleJobs.isEmpty {
            _ = controller.axManager.cancelParkFrameJobs(visibleJobs, reason: "revealed")
            controller.axManager.applyPositionsViaSkyLight(skyLightTargets, allowInactive: true)
            controller.axManager.unsuppressFrameWrites(visibleJobs)
        }
        if !frameUpdates.isEmpty {
            controller.axManager.applyFramesParallel(
                frameUpdates,
                terminalObserver: { [weak self, restoredHiddenStatesByToken] result in
                    self?.handleWorkspaceInactiveFloatingRestoreTerminalResult(
                        result,
                        restoredHiddenStatesByToken: restoredHiddenStatesByToken
                    )
                }
            )
        }
        return restoredCount
    }

    func handleWorkspaceInactiveFloatingRestoreTerminalResult(
        _ result: AXFrameApplyResult,
        restoredHiddenStatesByToken: [WindowToken: HiddenState]
    ) {
        guard result.confirmedFrame == nil,
              let failureReason = result.writeResult.failureReason,
              shouldReArmWorkspaceInactiveFloatingRestore(for: failureReason),
              let controller
        else {
            return
        }
        let token = WindowToken(pid: result.pid, windowId: result.windowId)
        guard let previousHiddenState = restoredHiddenStatesByToken[token],
              let entry = controller.workspaceManager.entry(for: token),
              let axRef = entry.axRef,
              sameAXWindowIdentity(axRef, result.expectedWindow),
              entry.mode == .floating,
              entry.layoutReason == .standard,
              controller.workspaceManager.hiddenState(for: token) == nil
        else {
            return
        }
        if let observedFrame = result.writeResult.observedFrame,
           let monitor = controller.workspaceManager.monitor(for: entry.workspaceId),
           monitor.visibleFrame.contains(CGPoint(x: observedFrame.midX, y: observedFrame.midY))
        {
            return
        }
        controller.withRuntimeFrameJobCancellationSuppressed {
            controller.workspaceManager.setHiddenState(previousHiddenState, for: token)
        }
    }

    private func shouldReArmWorkspaceInactiveFloatingRestore(
        for failureReason: AXFrameWriteFailureReason
    ) -> Bool {
        switch failureReason {
        case .sizeWriteFailed,
             .positionWriteFailed,
             .readbackFailed,
             .verificationMismatch,
             .staleElement,
             .timedOut:
            return true
        case .valueCreationFailed,
             .contextUnavailable,
             .cancelled,
             .suppressed:
            return false
        }
    }

    private func workspaceInactiveFloatingRestoreFrame(
        for entry: WindowState,
        monitor: Monitor
    ) -> CGRect? {
        guard let controller else { return nil }
        guard !isWindowOnKnownInactiveNativeSpace(entry.windowId) else { return nil }
        guard entry.mode == .floating,
              entry.layoutReason == .standard,
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              controller.workspaceManager.hiddenState(for: entry.token)?.workspaceInactive == true
        else {
            return nil
        }
        return controller.workspaceManager.resolvedFloatingFrame(for: entry.token, preferredMonitor: monitor)
    }

    func hideInactiveWorkspaces(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) {
        guard let controller else { return }
        reconcileSteamUpdaterVisibility(activeWorkspaceIds: activeWorkspaceIds)
        controller.niriEdgePictures.retainWorkspaces(activeWorkspaceIds)
        let workspaceEntries = workspaceEntriesSnapshot(on: controller)

        var allEntries: [(workspaceId: WorkspaceDescriptor.ID, windowId: Int)] = []
        allEntries.reserveCapacity(workspaceEntries.reduce(into: 0) { $0 += $1.entries.count })
        for snapshot in workspaceEntries {
            for entry in snapshot.entries where entry.axRef != nil {
                allEntries.append((snapshot.workspace.id, entry.windowId))
            }
        }
        controller.axManager.updateInactiveWorkspaceWindows(
            allEntries: allEntries,
            activeWorkspaceIds: activeWorkspaceIds,
            nativeInactiveWindowIds: nativeInactiveWindowIds()
        )

        var inactiveWindowJobs: [(pid: pid_t, windowId: Int)] = []
        let hiddenPlacementMonitors = controller.workspaceManager.monitors.map(HiddenPlacementMonitorContext.init)
        for snapshot in workspaceEntries where !activeWorkspaceIds.contains(snapshot.workspace.id) {
            for entry in snapshot.entries where entry.axRef != nil {
                inactiveWindowJobs.append((entry.pid, entry.windowId))
            }
        }
        if !inactiveWindowJobs.isEmpty {
            controller.axManager.cancelPendingFrameJobs(inactiveWindowJobs, reason: "inactive-workspace-hide")
        }

        let hides = inactiveHides(in: workspaceEntries, activeWorkspaceIds: activeWorkspaceIds, controller: controller)
        // Only windows that leave the screen in a switch must cover it until the revealed windows are resized.
        applyHides(hides.arrivals, reason: .workspaceInactive, hiddenPlacementMonitors: hiddenPlacementMonitors)
        applyHides(
            hides.targets,
            reason: .workspaceInactive,
            hiddenPlacementMonitors: hiddenPlacementMonitors,
            afterFrameWritesOf: hides.activeWindowIds
        )
    }

    private struct InactiveHides {
        var arrivals: [HideTarget] = []
        var targets: [HideTarget] = []
        var activeWindowIds: Set<Int> = []
    }

    private func inactiveHides(
        in workspaceEntries: [(workspace: WorkspaceDescriptor, entries: [WindowState])],
        activeWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        controller: WMController
    ) -> InactiveHides {
        let previouslyActiveWorkspaceIds = layoutState.lastHidePassActiveWorkspaceIds
        layoutState.lastHidePassActiveWorkspaceIds = activeWorkspaceIds
        let preferredSides = preferredHideSides(for: controller.workspaceManager.monitors)
        var hides = InactiveHides()
        for snapshot in workspaceEntries {
            if activeWorkspaceIds.contains(snapshot.workspace.id) {
                hides.activeWindowIds.formUnion(snapshot.entries.map(\.windowId))
                continue
            }
            guard let monitor = controller.workspaceManager.monitor(for: snapshot.workspace.id) else { continue }
            let wasHiddenBefore = previouslyActiveWorkspaceIds?.contains(snapshot.workspace.id) == false
            let side = preferredSides[monitor.id] ?? .right
            for target in hideTargets(snapshot.entries, monitor: monitor, side: side) {
                if wasHiddenBefore, isUnplaced(target.entry, controller: controller) {
                    hides.arrivals.append(target)
                } else {
                    hides.targets.append(target)
                }
            }
        }
        return hides
    }

    private func isUnplaced(_ entry: WindowState, controller: WMController) -> Bool {
        entry.hiddenState == nil && controller.axManager.lastAppliedFrame(for: entry.windowId) == nil
    }

    private func hideTargets(_ entries: [WindowState], monitor: Monitor, side: HideSide) -> [HideTarget] {
        guard let controller else { return [] }
        return entries.compactMap { entry in
            guard entry.target != .steamUpdater,
                  controller.workspaceManager.layoutReason(for: entry.token) != .nativeFullscreen
            else {
                return nil
            }
            if entry.axRef != nil { controller.axManager.markWindowInactive(entry.windowId) }
            if isWindowOnKnownInactiveNativeSpace(entry.windowId) {
                return nil
            }
            return HideTarget(entry: entry, monitor: monitor, side: side)
        }
    }
}
