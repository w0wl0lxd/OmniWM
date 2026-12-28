// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import QuartzCore

struct NiriLayoutChangeStart {
    let workspaceId: WorkspaceDescriptor.ID
    let snapshots: [WorkspaceDescriptor.ID: NiriLayoutSnapshot]
    let startedAt: TimeInterval
    let userActionCount: UInt64
    let sizes: [WindowToken: CGSize]
    let coversEveryNiriWorkspace: Bool
}

extension NiriLayoutHandler {
    func layoutChangeStart(in workspaceId: WorkspaceDescriptor.ID?) -> NiriLayoutChangeStart? {
        layoutChangeStart(in: workspaceId, coveringEveryNiriWorkspace: false)
    }

    func layoutChangeStartCoveringEveryNiriWorkspace(
        in workspaceId: WorkspaceDescriptor.ID?
    ) -> NiriLayoutChangeStart? {
        layoutChangeStart(in: workspaceId, coveringEveryNiriWorkspace: true)
    }

    private func layoutChangeStart(
        in workspaceId: WorkspaceDescriptor.ID?,
        coveringEveryNiriWorkspace: Bool
    ) -> NiriLayoutChangeStart? {
        guard let controller,
              let workspaceId,
              controller.isNiriStrip(workspaceId),
              let engine = controller.niriEngine,
              let main = engine.layoutSnapshot(in: workspaceId, focused: focusedToken(in: workspaceId))
        else { return nil }
        var snapshots = [workspaceId: main]
        var sizes = engine.windowSizes(in: workspaceId)
        if coveringEveryNiriWorkspace {
            captureEveryOtherNiriWorkspace(into: &snapshots, sizes: &sizes, engine: engine, controller: controller)
        }
        return NiriLayoutChangeStart(
            workspaceId: workspaceId,
            snapshots: snapshots,
            startedAt: layoutStepClock(),
            userActionCount: controller.userActionCount,
            sizes: sizes,
            coversEveryNiriWorkspace: coveringEveryNiriWorkspace
        )
    }

    func coveringEveryNiriWorkspace(_ start: NiriLayoutChangeStart?) -> NiriLayoutChangeStart? {
        guard let start, !start.coversEveryNiriWorkspace, let controller, let engine = controller.niriEngine else {
            return start
        }
        var snapshots = start.snapshots
        var sizes = start.sizes
        captureEveryOtherNiriWorkspace(into: &snapshots, sizes: &sizes, engine: engine, controller: controller)
        return NiriLayoutChangeStart(
            workspaceId: start.workspaceId,
            snapshots: snapshots,
            startedAt: start.startedAt,
            userActionCount: start.userActionCount,
            sizes: sizes,
            coversEveryNiriWorkspace: true
        )
    }

    private func captureEveryOtherNiriWorkspace(
        into snapshots: inout [WorkspaceDescriptor.ID: NiriLayoutSnapshot],
        sizes: inout [WindowToken: CGSize],
        engine: NiriLayoutEngine,
        controller: WMController
    ) {
        for other in controller.workspaceManager.workspaces.map(\.id)
            where snapshots.index(forKey: other) == nil && controller.workspaceManager
            .activeLayoutKind(for: other) == .niri
        {
            snapshots[other] = engine.layoutSnapshot(in: other, focused: focusedToken(in: other))
            sizes.merge(engine.windowSizes(in: other)) { here, _ in here }
        }
    }

    func activeLayoutChangeStart() -> NiriLayoutChangeStart? {
        layoutChangeStart(in: controller?.activeWorkspace()?.id)
    }

    func recordLayoutChange(since start: NiriLayoutChangeStart?) {
        guard let start, let engine = controller?.niriEngine else { return }
        engine.recordLayoutChanges(
            in: start.workspaceId,
            since: start.snapshots,
            coveringEveryWorkspace: start.coversEveryNiriWorkspace,
            timing: NiriLayoutStepTiming(
                startedAt: start.startedAt,
                recordedAt: layoutStepClock(),
                sizesAtStart: start.sizes,
                userActionCountAtStart: start.userActionCount
            )
        )
        scheduleOverflowCheck()
    }

    @discardableResult
    func stepLayoutHistory(
        _ direction: NiriLayoutHistoryDirection,
        in requestedWorkspaceId: WorkspaceDescriptor.ID? = nil,
        keepingFocus: Bool = false
    ) -> Bool {
        guard let controller,
              let workspaceId = requestedWorkspaceId ?? layoutHistoryWorkspaceId(),
              controller.isNiriStrip(workspaceId),
              let engine = controller.niriEngine,
              !engine.isLiveColumnMoveActive(in: workspaceId),
              !engine.isLiveStackDropPending(in: workspaceId),
              !isMouseResizeUnderway(engine: engine)
        else { return false }
        if applyLayoutHistoryStep(
            in: workspaceId,
            keepingFocus: keepingFocus,
            frontsRestoredWindow: !keepingFocus,
            step: { engine, wsId, focused in
                engine.stepLayoutHistory(direction, in: wsId, focused: focused)
            }
        ) {
            return true
        }
        if let result = stepMixedLayoutHistory(
            direction, in: workspaceId, keepingFocus: keepingFocus, engine: engine, controller: controller
        ) { return result }
        return stepLayoutHistoryAcrossWorkspaces(
            direction, in: workspaceId, keepingFocus: keepingFocus, engine: engine, controller: controller
        )
    }

    private func stepLayoutHistoryAcrossWorkspaces(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID,
        keepingFocus: Bool,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> Bool {
        guard let entry = engine.peekLayoutHistory(direction, in: workspaceId) else { return false }
        let transfers = engine.layoutHistoryTransfers(entry, in: workspaceId)
        let focused = focusedToken(in: workspaceId)
        guard !transfers.isEmpty,
              canPerformCrossWorkspaceNiriTransfers(transfers, in: workspaceId, engine: engine, controller: controller),
              var inverse = engine.layoutSnapshot(in: workspaceId, focused: focused)
        else {
            return false
        }
        inverse.away = engine.awayParts(for: transfers.bringIn)
        let drawn = engine.drawnLayout(in: workspaceId)
        for item in transfers.bringIn {
            transferWindow(item.token, to: workspaceId)
        }
        for away in transfers.sendAway {
            for token in away.tokens {
                transferWindow(token, to: away.workspaceId)
            }
        }
        let broughtBack = transfers.bringIn.last?.token
        let followed = followedTransferredWindow(
            for: transfers,
            keepingFocus: keepingFocus,
            engine: engine,
            controller: controller
        )
        let stepped = applyLayoutHistoryStep(
            in: workspaceId,
            drawn: drawn,
            focusedBefore: focused,
            keepingFocus: keepingFocus,
            frontsRestoredWindow: !keepingFocus && followed == nil
        ) { engine, wsId, _ in
            engine.commitTransferredLayoutHistoryStep(direction, in: wsId, inverse: inverse).map { step in
                broughtBack.map { NiriLayoutHistoryStep(focused: $0) } ?? step
            }
        }
        for other in Set(entry.away.map(\.workspaceId) + transfers.bringIn.map(\.from)) {
            requestLayoutCommandRelayout(in: other)
        }
        if stepped, let followed, let window = engine.findNode(for: followed.token, in: followed.workspaceId) {
            controller.workspaceManager
                .withNiriViewportState(for: followed.workspaceId) { $0.selectedNodeId = window.id }
            frontRestoredWindow(window, in: followed.workspaceId, controller: controller)
        }
        return stepped
    }

    private func followedTransferredWindow(
        for transfers: NiriLayoutTransfers,
        keepingFocus: Bool,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> (token: WindowToken, workspaceId: WorkspaceDescriptor.ID)? {
        guard transfers.bringIn.isEmpty else { return nil }
        let keyboardFocus = controller.focusedManagedTokenForCommand()
        for away in transfers.sendAway.reversed() where isShownOnADisplay(away.workspaceId) {
            guard let token = away.tokens.last(where: { engine.findNode(for: $0, in: away.workspaceId) != nil })
            else {
                continue
            }
            return !keepingFocus || token == keyboardFocus ? (token: token, workspaceId: away.workspaceId) : nil
        }
        return nil
    }

    private func canPerformCrossWorkspaceNiriTransfers(
        _ transfers: NiriLayoutTransfers,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> Bool {
        if !transfers.bringIn.isEmpty, controller.workspaceManager.monitor(for: workspaceId) == nil {
            return false
        }
        for item in transfers.bringIn {
            guard isTransferableNiriWorkspace(item.from, engine: engine, controller: controller),
                  isTransferableWindow(item.token, in: item.from, controller: controller)
            else {
                return false
            }
        }
        for away in transfers.sendAway {
            guard isTransferableNiriWorkspace(away.workspaceId, engine: engine, controller: controller) else {
                return false
            }
            for token in away.tokens {
                guard isTransferableWindow(token, in: workspaceId, controller: controller) else {
                    return false
                }
            }
        }
        return true
    }

    private func isTransferableNiriWorkspace(
        _ workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> Bool {
        let manager = controller.workspaceManager
        return manager.descriptor(for: workspaceId) != nil
            && manager.monitor(for: workspaceId) != nil
            && manager.activeLayoutKind(for: workspaceId) == .niri
            && !engine.isLiveColumnMoveActive(in: workspaceId)
            && !engine.isLiveStackDropPending(in: workspaceId)
    }

    private func isTransferableWindow(
        _ token: WindowToken,
        in sourceWorkspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) -> Bool {
        let manager = controller.workspaceManager
        return manager.handle(for: token) != nil
            && !manager.isWindowSuppressedByMacOS(token)
            && manager.entry(for: token)?.target.hostedMetadata?.role.parent == nil
            && manager.workspace(for: token) == sourceWorkspaceId
    }

    func frontRestoredWindow(
        _ window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) {
        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: window.id,
            focusedToken: window.token,
            in: workspaceId,
            onMonitor: controller.workspaceManager.monitorId(for: workspaceId)
        )
        controller.focusWindow(window.token)
    }

    func isShownOnADisplay(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let manager = controller?.workspaceManager, let monitorId = manager.monitorId(for: workspaceId) else {
            return false
        }
        return manager.activeWorkspace(on: monitorId)?.id == workspaceId
    }

    func layoutHistoryWorkspaceId() -> WorkspaceDescriptor.ID? {
        guard let controller else { return nil }
        if let token = controller.focusedManagedTokenForCommand(),
           let workspaceId = controller.workspaceManager.entry(for: token)?.workspaceId,
           controller.workspaceManager.visibleWorkspaceIds().contains(workspaceId)
        {
            return workspaceId
        }
        return controller.activeWorkspace()?.id
    }

    func focusedToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        guard let controller, let engine = controller.niriEngine else { return nil }
        let selected = controller.workspaceManager.niriViewportState(for: workspaceId).selectedNodeId
        return selected.flatMap { engine.findNode(by: $0, in: workspaceId) as? NiriWindow }?.token
    }

    private func transferWindow(_ token: WindowToken, to workspaceId: WorkspaceDescriptor.ID) {
        guard let controller, let handle = controller.workspaceManager.handle(for: token) else { return }
        let navigation = controller.workspaceNavigationHandler
        guard let mutation = navigation.moveWindow(
            handle: handle, toWorkspaceId: workspaceId, placement: .append
        ).mutation else { return }
        navigation.finishWorkspaceMove(mutation, focusPolicy: .retainCurrent)
    }

    func applyLayoutHistoryStep(
        in workspaceId: WorkspaceDescriptor.ID,
        drawn earlierDrawn: NiriDrawnLayout? = nil,
        focusedBefore: WindowToken? = nil,
        keepingFocus: Bool = false,
        frontsRestoredWindow: Bool = true,
        step: (NiriLayoutEngine, WorkspaceDescriptor.ID, WindowToken?) -> NiriLayoutHistoryStep?
    ) -> Bool {
        guard let controller else { return false }
        var stepped = false
        var fronted: NiriWindow?
        withNiriWorkspaceContext(for: workspaceId) { engine, wsId, motion, state, monitor, workingFrame, gaps, orientation in
            let selected = state.selectedNodeId.flatMap { engine.findNode(by: $0, in: wsId) as? NiriWindow }?.token
            let focused = earlierDrawn == nil ? selected : focusedBefore
            let drawn = earlierDrawn ?? engine.drawnLayout(in: wsId)
            guard let step = step(engine, wsId, focused) else { return }
            let context = NiriInteractionContext(
                workspaceId: wsId,
                motion: motion,
                workingFrame: workingFrame,
                gaps: gaps,
                orientation: orientation
            )
            let kept = keepingFocus ? focused.flatMap { engine.findNode(for: $0, in: wsId) == nil ? nil : $0 } : nil
            if let token = kept ?? step.focused ?? focused, let window = engine.findNode(for: token, in: wsId) {
                if token != focused { fronted = window }
                selectRestoredWindow(window, engine: engine, context: context, state: &state)
            }
            let anchor = state.selectedNodeId.flatMap { engine.findNode(by: $0, in: wsId) as? NiriWindow }
                ?? engine.root(for: wsId)?.allWindows.first
            if let anchor {
                let operation = NiriOperationContext(
                    controller: controller,
                    engine: engine,
                    motion: motion,
                    wsId: wsId,
                    windowNode: anchor,
                    monitor: monitor,
                    orientation: orientation,
                    workingFrame: workingFrame,
                    gaps: gaps
                )
                animateRestoredLayout(from: drawn, operation: operation, context: context, state: state)
            }
            recordLayoutOperation(.columnMoved, in: wsId)
            requestLayoutCommandRelayout(in: wsId)
            startScrollAnimationIfNeeded(for: wsId, state: state, engine: engine)
            stepped = true
        }
        if frontsRestoredWindow, let fronted {
            frontRestoredWindow(fronted, in: workspaceId, controller: controller)
        }
        return stepped
    }

    private func selectRestoredWindow(
        _ window: NiriWindow,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        state.selectedNodeId = window.id
        let span = engine.findColumn(containing: window, in: context.workspaceId)
            .flatMap { engine.columnScreenSpan($0, context: context, state: state) }
        let shown = span.map {
            $0.lowerBound >= context.primaryOrigin - 0.5 && $0.upperBound <= context.primaryEnd + 0.5
        } ?? false
        if !shown {
            engine.ensureSelectionVisible(node: window, context: context, state: &state)
        }
    }

    private func animateRestoredLayout(
        from drawn: NiriDrawnLayout,
        operation: NiriOperationContext,
        context: NiriInteractionContext,
        state: ViewportState
    ) {
        let now = operation.engine.animationTime(in: operation.wsId)
        operation.engine.stopWindowMoveAnimations(in: operation.wsId)
        let settled = operation.settledFrames(state: state)
        operation.engine.animateRestoredWidths(from: drawn, settled: settled, context: context)
        var drawnView = state
        let manager = operation.controller.workspaceManager
        drawnView.viewOffset = manager.animationDriver.plannedRenderOffset(
            in: operation.wsId,
            localState: state,
            storeOffset: manager.niriViewportState(for: operation.wsId).viewOffset,
            at: now
        )
        operation.engine.animateRestoredWindows(
            from: drawn,
            start: operation.predictedFrames(state: drawnView, at: now),
            context: context
        )
    }
}
