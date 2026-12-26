// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

extension WorkspaceNavigationHandler {
    @discardableResult
    func switchWorkspace(index: Int, autoBackAndForth: Bool = false, anywhere: Bool = false) -> ExternalCommandResult {
        guard index >= 0, index < Int.max else { return .invalidArguments }
        return selectWorkspace(rawID: String(index + 1), anywhere: anywhere, autoBackAndForth: autoBackAndForth)
    }

    func canSkipSwitch(toVisibleWorkspace workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let controller else { return true }
        let nativeFocusWorkspaceId = controller.workspaceManager.nativeManagedFocusToken
            .flatMap { controller.workspaceManager.workspace(for: $0) }
        return nativeFocusWorkspaceId == nil || nativeFocusWorkspaceId == workspaceId
    }

    @discardableResult
    func switchWorkspace(
        rawWorkspaceID: String,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = []
    ) -> Bool {
        selectWorkspace(rawID: rawWorkspaceID, affectedWorkspaces: affectedWorkspaces) == .executed
    }

    private func pendingWorkspaceDescriptor(
        on monitorId: Monitor.ID,
        in controller: WMController
    ) -> WorkspaceDescriptor? {
        guard controller.settings.slideWorkspaceSwitchesUntracked,
              let pendingId = controller.layoutRefreshController.workspaceSwipe.pendingSwitchTarget(on: monitorId)
        else { return nil }
        return controller.workspaceManager.descriptor(for: pendingId)
    }

    private func cancelUncommittedFlightIfNeeded(on monitorId: Monitor.ID, in controller: WMController) {
        let swipe = controller.layoutRefreshController.workspaceSwipe
        swipe.dropPendingSwitch(on: monitorId)
        if let existing = swipe.flights[monitorId], !existing.committing {
            swipe.cancel(existing, reason: "keyboard", settlingFocus: false)
        }
    }

    private func selectWorkspace(
        rawID: String,
        anywhere: Bool = false,
        autoBackAndForth: Bool = false,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = []
    ) -> ExternalCommandResult {
        guard let controller,
              let targetId = controller.workspaceManager.workspaceId(named: rawID)
        else { return .notFound }
        let monitorId = interactionMonitorId(for: controller)
        let activeCurrent = controller.activeWorkspace()
        let pendingCurrent = monitorId.flatMap { pendingWorkspaceDescriptor(on: $0, in: controller) }
        let current = pendingCurrent ?? activeCurrent
        if let current, current.id == targetId,
           pendingCurrent?.id == targetId || canSkipSwitch(toVisibleWorkspace: current.id)
        {
            guard autoBackAndForth else { return .noChange }
            workspaceBackAndForth()
            return .executed
        }
        guard let targetMonitor = controller.workspaceManager.monitorForWorkspace(targetId) else { return .notFound }
        if anywhere {
            cancelUncommittedFlightIfNeeded(on: targetMonitor.id, in: controller)
            return focusWorkspaceAnywhere(targetId, on: targetMonitor, from: activeCurrent, controller: controller)
        }
        if controller.settings.slideWorkspaceSwitchesUntracked, affectedWorkspaces.isEmpty,
           let monitorId,
           let current,
           controller.workspaceManager.monitor(for: current.id)?.id == monitorId,
           targetMonitor.id == monitorId,
           controller.layoutRefreshController.workspaceSwipe.animateSwitch(
               to: targetId, on: monitorId, isNext: nil,
               orElse: controller.workspaceSlideMayWait
                   ? { [weak self] in _ = self?.selectWithoutSlide(rawID: rawID, on: monitorId) } : nil
           )
        {
            return .executed
        }
        return selectWithoutSlide(rawID: rawID, on: targetMonitor.id, affectedWorkspaces: affectedWorkspaces)
    }

    private func selectWithoutSlide(
        rawID: String, on monitorId: Monitor.ID, affectedWorkspaces: Set<WorkspaceDescriptor.ID> = []
    ) -> ExternalCommandResult {
        guard let controller else { return .notFound }
        cancelUncommittedFlightIfNeeded(on: monitorId, in: controller)
        if let active = controller.activeWorkspace() { saveNiriViewportState(for: active.id) }
        guard let result = controller.workspaceManager.focusWorkspace(named: rawID) else { return .notFound }
        finishImmediateSwitch(to: result.workspace.id, on: result.monitor, affectedWorkspaces: affectedWorkspaces)
        return .executed
    }

    func focusWorkspaceFromBar(id targetId: WorkspaceDescriptor.ID, focusOrigin: ManagedFocusOrigin?) -> Bool {
        guard let controller, controller.workspaceManager.descriptor(for: targetId) != nil,
              let targetMonitor = controller.workspaceManager.monitorForWorkspace(targetId)
        else { return false }
        let activeCurrent = controller.activeWorkspace()
        if targetMonitor.id == interactionMonitorId(for: controller) {
            let pendingCurrent = pendingWorkspaceDescriptor(on: targetMonitor.id, in: controller)
            if pendingCurrent?.id == targetId { return true }
            if controller.settings.slideWorkspaceSwitchesUntracked,
               let current = pendingCurrent ?? activeCurrent, current.id != targetId,
               controller.layoutRefreshController.workspaceSwipe.animateSwitch(
                   to: targetId, on: targetMonitor.id, isNext: nil,
                   focusOrigin: focusOrigin ?? .workspaceSwipeHandoff,
                   orElse: controller.workspaceSlideMayWait || focusOrigin == .pointerSelection
                       ? { [weak self] in
                           _ = self?.focusFromBarWithoutSlide(
                               id: targetId, on: targetMonitor.id, focusOrigin: focusOrigin
                           )
                       } : nil
               )
            {
                return true
            }
        }
        return focusFromBarWithoutSlide(id: targetId, on: targetMonitor.id, focusOrigin: focusOrigin)
    }

    private func focusFromBarWithoutSlide(
        id targetId: WorkspaceDescriptor.ID, on monitorId: Monitor.ID, focusOrigin: ManagedFocusOrigin?
    ) -> Bool {
        guard let controller else { return false }
        cancelUncommittedFlightIfNeeded(on: monitorId, in: controller)
        let activeCurrent = controller.activeWorkspace()
        if let activeCurrent { saveNiriViewportState(for: activeCurrent.id) }
        guard let result = controller.workspaceManager.focusWorkspace(id: targetId) else { return false }
        if let focusToken = controller.resolveAndSetWorkspaceFocusToken(for: targetId) {
            _ = controller.windowActionHandler.prepareDwindleNavigationTarget(focusToken, workspaceId: targetId)
        }
        finishImmediateSwitch(
            to: targetId, on: activeCurrent?.id == targetId ? nil : result.monitor,
            focusOrigin: focusOrigin ?? .keyboardOrProgrammatic
        )
        return true
    }

    private func finishImmediateSwitch(
        to workspaceId: WorkspaceDescriptor.ID, on monitor: Monitor?,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = []
    ) {
        if let monitor {
            controller?.layoutRefreshController.workspaceSwipe.noteSwitchWithoutPresentation(
                on: monitor.id, focusOrigin: focusOrigin
            )
        }
        commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: workspaceId, monitor: monitor, startScrollAnimation: false,
            focusOrigin: focusOrigin, affectedWorkspaces: affectedWorkspaces
        )
    }

    struct SwitchOrigin {
        let id: WorkspaceDescriptor.ID?
    }

    @discardableResult
    func switchWorkspaceRelative(
        isNext: Bool,
        wrapAround: Bool = true,
        monitorId explicitMonitorId: Monitor.ID? = nil,
        interactionOrigin: @autoclosure () -> SwitchOrigin? = nil
    ) -> SwitchOrigin? {
        guard let controller else { return nil }
        guard let currentMonitorId = explicitMonitorId ?? interactionMonitorId(for: controller)
        else { return nil }
        let slides = controller.settings.slideWorkspaceSwitchesUntracked
        let pendingId = slides
            ? controller.layoutRefreshController.workspaceSwipe.pendingSwitchTarget(on: currentMonitorId)
            : nil
        let pendingWorkspace = pendingId.flatMap { controller.workspaceManager.descriptor(for: $0) }
        let resolvedWorkspace = pendingWorkspace ?? (explicitMonitorId == nil
            ? controller.activeWorkspace()
            : controller.workspaceManager.activeWorkspaceOrFirst(on: currentMonitorId))
        guard let currentWorkspace = resolvedWorkspace else { return nil }
        let skipEmpty = skipsEmptyWorkspaces(on: currentMonitorId)

        let targetWorkspace: WorkspaceDescriptor? = if isNext {
            controller.workspaceManager.nextWorkspaceInOrder(
                on: currentMonitorId,
                from: currentWorkspace.id,
                wrapAround: wrapAround,
                skipEmpty: skipEmpty
            )
        } else {
            controller.workspaceManager.previousWorkspaceInOrder(
                on: currentMonitorId,
                from: currentWorkspace.id,
                wrapAround: wrapAround,
                skipEmpty: skipEmpty
            )
        }

        guard let targetWorkspace else { return nil }
        let origin = pendingWorkspace == nil && explicitMonitorId == nil
            ? SwitchOrigin(id: currentWorkspace.id)
            : interactionOrigin()
        activateWorkspaceInOrder(
            targetWorkspace, from: currentWorkspace.id, on: currentMonitorId, isNext: isNext, animated: slides
        )
        return origin
    }

    func scrollStatusItem(by offset: Int, on monitorId: Monitor.ID) -> Bool {
        guard let controller, controller.commandsEnabled, !controller.isOverviewOpen(),
              let current = controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId),
              let target = controller.workspaceManager.adjacentWorkspaceInOrder(
                  on: monitorId, from: current.id, offset: offset,
                  wrapAround: controller.settings.workspaces.switchWrapAroundUntracked,
                  skipEmpty: skipsEmptyWorkspaces(on: monitorId)
              ),
              activateWorkspaceInOrder(target, from: current.id, on: monitorId, focusOrigin: .pointerSelection)
        else { return false }
        controller.noteStatusItemScroll(from: current.id, to: target.id)
        return true
    }

    func switchWorkspaceBySwipe(isNext: Bool, monitorId: Monitor.ID) {
        guard let controller,
              let currentWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId),
              let targetWorkspace = swipeTargetWorkspace(
                  isNext: isNext, from: currentWorkspace.id, on: monitorId, createIfNeeded: true
              )
        else { return }
        activateWorkspaceInOrder(
            targetWorkspace, from: currentWorkspace.id, on: monitorId, isNext: isNext,
            animated: controller.settings.slideWorkspaceSwitchesUntracked
        )
    }

    func swipeTargetWorkspace(
        isNext: Bool,
        from workspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID,
        createIfNeeded: Bool
    ) -> WorkspaceDescriptor? {
        guard let controller else { return nil }
        let manager = controller.workspaceManager
        let edgeBehavior = controller.settings.gestures.workspaceSwipeEdgeBehavior
        let skipEmpty = skipsEmptyWorkspaces(on: monitorId)
        let wrapAround = edgeBehavior == .cycle
        let adjacent = isNext
            ? manager.nextWorkspaceInOrder(
                on: monitorId,
                from: workspaceId,
                wrapAround: wrapAround,
                skipEmpty: skipEmpty
            )
            : manager.previousWorkspaceInOrder(
                on: monitorId, from: workspaceId, wrapAround: wrapAround, skipEmpty: skipEmpty
            )
        guard adjacent == nil, edgeBehavior == .onePast, isNext, manager.isOccupied(workspaceId) else {
            return adjacent
        }
        let ordered = manager.workspaces(on: monitorId)
        if let index = ordered.firstIndex(where: { $0.id == workspaceId }),
           let empty = ordered[(index + 1)...].first(where: { !manager.isOccupied($0.id) })
        {
            return empty
        }
        return createIfNeeded ? createOverviewWorkspace(on: monitorId) : nil
    }

    func skipsEmptyWorkspaces(on monitorId: Monitor.ID) -> Bool {
        guard let controller, let monitor = controller.workspaceManager.monitor(byId: monitorId) else {
            return false
        }
        return controller.settings.workspaceBar.resolved(for: monitor).hideEmptyWorkspaces
    }

    func workspaceSlot(_ slot: Int, on originatingMonitor: Monitor.ID? = nil) -> WorkspaceDescriptor? {
        guard let controller, slot >= 1,
              let monitorId = originatingMonitor ?? interactionMonitorId(for: controller)
        else { return nil }
        let ordered = controller.workspaceManager.workspaces(on: monitorId)
        return ordered.indices.contains(slot - 1) ? ordered[slot - 1] : nil
    }

    @discardableResult
    func switchWorkspaceSlot(_ slot: Int) -> Bool {
        switchWorkspaceSlotResult(slot, autoBackAndForth: false) == .executed
    }

    func switchWorkspaceSlotResult(
        _ slot: Int, autoBackAndForth: Bool, on originatingMonitor: Monitor.ID? = nil
    ) -> ExternalCommandResult {
        guard slot >= 1 else { return .invalidArguments }
        guard let controller,
              let monitorId = originatingMonitor ?? interactionMonitorId(for: controller),
              let targetWorkspace = workspaceSlot(slot, on: monitorId),
              let activeWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId)
        else { return .notFound }
        let pendingWorkspace = pendingWorkspaceDescriptor(on: monitorId, in: controller)
        let currentWorkspace = pendingWorkspace ?? activeWorkspace
        if currentWorkspace.id == targetWorkspace.id,
           pendingWorkspace?.id == targetWorkspace.id || canSkipSwitch(toVisibleWorkspace: targetWorkspace.id)
        {
            guard autoBackAndForth else { return .noChange }
            workspaceBackAndForth(on: originatingMonitor)
            return .executed
        }
        return activateWorkspaceInOrder(
            targetWorkspace, from: activeWorkspace.id, on: monitorId,
            animated: controller.settings.slideWorkspaceSwitchesUntracked
        ) ? .executed : .notFound
    }

    @discardableResult
    private func activateWorkspaceInOrder(
        _ targetWorkspace: WorkspaceDescriptor,
        from currentWorkspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID,
        isNext: Bool? = nil,
        animated: Bool = false,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> Bool {
        guard let controller else { return false }
        if animated, controller.layoutRefreshController.workspaceSwipe.animateSwitch(
            to: targetWorkspace.id, on: monitorId, isNext: isNext,
            focusOrigin: focusOrigin == .pointerSelection ? .pointerSelection : .workspaceSwipeHandoff,
            orElse: controller.workspaceSlideMayWait
                ? { [weak self] in
                    _ = self?.activateWithoutSlide(
                        targetWorkspace, from: currentWorkspaceId, on: monitorId, focusOrigin: focusOrigin
                    )
                } : nil
        ) {
            return true
        }
        return activateWithoutSlide(targetWorkspace, from: currentWorkspaceId, on: monitorId, focusOrigin: focusOrigin)
    }

    private func activateWithoutSlide(
        _ targetWorkspace: WorkspaceDescriptor, from currentWorkspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID, focusOrigin: ManagedFocusOrigin
    ) -> Bool {
        guard let controller else { return false }
        cancelUncommittedFlightIfNeeded(on: monitorId, in: controller)
        let leaving = controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId)?.id ?? currentWorkspaceId
        saveNiriViewportState(for: leaving)
        guard controller.workspaceManager.setActiveWorkspace(targetWorkspace.id, on: monitorId) else {
            return false
        }
        if focusOrigin == .pointerSelection, controller.workspaceManager.windowCount(in: targetWorkspace.id) == 0 {
            controller.workspaceManager.clearWorkspaceFocus(in: currentWorkspaceId)
        }

        let monitor = controller.workspaceManager.monitor(for: targetWorkspace.id)
            ?? controller.workspaceManager.monitor(byId: monitorId)
        finishImmediateSwitch(to: targetWorkspace.id, on: monitor, focusOrigin: focusOrigin)
        return true
    }

    func saveNiriViewportState(for workspaceId: WorkspaceDescriptor.ID) {
        guard let controller else { return }
        guard controller.workspaceManager.activeLayoutKind(for: workspaceId) == .niri else { return }
        guard let engine = controller.niriEngine else { return }

        if let focusedToken = controller.workspaceManager.selectedManagedToken,
           controller.workspaceManager.workspace(for: focusedToken) == workspaceId,
           let focusedNode = engine.findNode(for: focusedToken, in: workspaceId)
        {
            commitWorkspaceSelection(
                nodeId: focusedNode.id,
                focusedToken: focusedToken,
                in: workspaceId
            )
        }
    }

    private func focusWorkspaceAnywhere(
        _ targetWsId: WorkspaceDescriptor.ID,
        on targetMonitor: Monitor,
        from currentWorkspace: WorkspaceDescriptor?,
        controller: WMController
    ) -> ExternalCommandResult {
        if let currentWorkspace {
            saveNiriViewportState(for: currentWorkspace.id)
        }

        let currentMonitorId = interactionMonitorId(for: controller)

        if let currentMonitorId, currentMonitorId != targetMonitor.id {
            if let currentTargetWs = controller.workspaceManager.activeWorkspace(on: targetMonitor.id) {
                saveNiriViewportState(for: currentTargetWs.id)
            }
        }

        guard controller.workspaceManager.setActiveWorkspace(targetWsId, on: targetMonitor.id) else { return .notFound }

        controller.syncMonitorsToNiriEngine()

        finishImmediateSwitch(to: targetWsId, on: targetMonitor)
        return .executed
    }

    @discardableResult
    func workspaceBackAndForth(on originatingMonitor: Monitor.ID? = nil) -> SwitchOrigin? {
        guard let controller else { return nil }
        guard let currentMonitorId = originatingMonitor ?? interactionMonitorId(for: controller)
        else { return nil }

        let pendingWorkspace = pendingWorkspaceDescriptor(on: currentMonitorId, in: controller)
        let activeWorkspace: WorkspaceDescriptor?
        let prevWorkspace: WorkspaceDescriptor?
        if let pendingWorkspace {
            let currentActive = if originatingMonitor != nil {
                controller.workspaceManager.activeWorkspaceOrFirst(on: currentMonitorId)
            } else {
                controller.activeWorkspace()
            }
            activeWorkspace = currentActive
            if let currentActive, pendingWorkspace.id != currentActive.id {
                prevWorkspace = currentActive
            } else {
                prevWorkspace = controller.workspaceManager.previousWorkspace(on: currentMonitorId)
            }
        } else {
            guard let previous = controller.workspaceManager.previousWorkspace(on: currentMonitorId) else {
                return nil
            }
            prevWorkspace = previous
            activeWorkspace = if originatingMonitor != nil {
                controller.workspaceManager.activeWorkspaceOrFirst(on: currentMonitorId)
            } else {
                controller.activeWorkspace()
            }
        }
        guard let prevWorkspace else {
            return nil
        }
        let currentWorkspace = pendingWorkspace ?? activeWorkspace

        let origin = SwitchOrigin(id: currentWorkspace?.id)
        if controller.settings.slideWorkspaceSwitchesUntracked, let currentWorkspace,
           controller.workspaceManager.monitor(for: currentWorkspace.id)?.id == currentMonitorId,
           controller.workspaceManager.monitor(for: prevWorkspace.id)?.id == currentMonitorId
        {
            activateWorkspaceInOrder(
                prevWorkspace,
                from: activeWorkspace?.id ?? currentWorkspace.id,
                on: currentMonitorId,
                animated: true
            )
            return origin
        }
        cancelUncommittedFlightIfNeeded(on: currentMonitorId, in: controller)
        if let activeWorkspace {
            saveNiriViewportState(for: activeWorkspace.id)
        }

        guard controller.workspaceManager.setActiveWorkspace(prevWorkspace.id, on: currentMonitorId) else {
            return origin
        }

        let monitor = controller.workspaceManager.monitor(for: prevWorkspace.id)
            ?? controller.workspaceManager.monitor(byId: currentMonitorId)
        finishImmediateSwitch(to: prevWorkspace.id, on: monitor)
        return origin
    }

    func resolveOrCreateAdjacentWorkspace(
        from workspaceId: WorkspaceDescriptor.ID,
        direction: Direction,
        on monitorId: Monitor.ID,
        requiredLayoutKind: ActiveLayoutKind? = nil
    ) -> WorkspaceDescriptor? {
        guard let controller else { return nil }
        let wm = controller.workspaceManager

        let existing: WorkspaceDescriptor? = if direction == .down {
            wm.nextWorkspaceInOrder(on: monitorId, from: workspaceId, wrapAround: false)
        } else {
            wm.previousWorkspaceInOrder(on: monitorId, from: workspaceId, wrapAround: false)
        }
        if let existing { return existing }

        guard let currentName = wm.descriptor(for: workspaceId)?.name,
              let currentNumber = Int(currentName)
        else { return nil }

        var candidateNumber = direction == .down ? currentNumber + 1 : currentNumber - 1
        while candidateNumber > 0 {
            let candidateName = String(candidateNumber)
            if wm.workspaceId(named: candidateName) == nil {
                let candidateLayoutKind: ActiveLayoutKind = controller.settings.workspaces
                    .layoutType(for: candidateName)
                    == .dwindle ? .dwindle : .niri
                guard requiredLayoutKind == nil || candidateLayoutKind == requiredLayoutKind else { return nil }
                guard let workspace = wm.createDynamicWorkspace(named: candidateName, on: monitorId) else {
                    return nil
                }
                controller.syncMonitorsToNiriEngine()
                return workspace
            }
            let delta = direction == .down ? 1 : -1
            let next = candidateNumber.addingReportingOverflow(delta)
            guard !next.overflow else { return nil }
            candidateNumber = next.partialValue
        }
        return nil
    }
}
