// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension NiriLayoutHandler {
    func handleNewWindowArrival(
        pass: NiriLayoutPass,
        state: inout ViewportState,
        insertion: InsertionContext,
        existingHandleIds: Set<WindowToken>,
        snapshot: NiriWorkspaceSnapshot
    ) -> ArrivalContext {
        let wasEmpty = existingHandleIds.subtracting(snapshot.excludedTokens).isEmpty
        let newTokens = loudArrivals(insertion, pass: pass, state: state, snapshot: snapshot, wasEmpty: wasEmpty)

        var arrival = ArrivalContext(
            activateWindowToken: nil, rememberedFocusToken: nil,
            hasNewWindowArrival: false, shouldStartScrollForNewWindow: false
        )
        if snapshot.hasCompletedInitialRefresh,
           let newToken = nativeArrivalToken(in: newTokens) ?? preferredArrivalToken(in: newTokens),
           let newNode = pass.engine.findNode(for: newToken, in: pass.wsId),
           snapshot.isActiveWorkspace
        {
            let isTabLocalArrival = insertion.tabLocalTokens.contains(newToken)
            if pass.engine.isLiveColumnMoveActive(in: pass.wsId) {
                MouseTrace.record("niri arrival during live drag ws=\(pass.wsId) token=\(TraceFormat.token(newToken))")
            }
            state.selectedNodeId = newNode.id

            if wasEmpty {
                activateFirstArrival(newNode, pass: pass, state: &state, excludedTokens: snapshot.excludedTokens)
            } else if isTabLocalArrival {
                activateTabLocalWindow(
                    newNode,
                    pass: pass,
                    state: &state,
                    viewOrigin: insertion.viewOriginBeforeInsertion
                )
            } else if let newCol = pass.engine.column(of: newNode),
                      let newColIdx = pass.engine.columnIndex(of: newCol, in: pass.wsId)
            {
                resolvePrimaryContainerSpansIfNeeded(pass: pass)

                let shouldRestorePrevOffset = newColIdx == state.activeColumnIndex + 1
                let offsetBeforeActivation = state.viewOffset

                pass.engine.ensureSelectionVisible(
                    node: newNode,
                    context: pass.interactionContext,
                    state: &state,
                    fromContainerIndex: state.activeColumnIndex
                )

                if shouldRestorePrevOffset {
                    state.activatePrevColumnOnRemoval = offsetBeforeActivation
                }
            }
            arrival.rememberedFocusToken = newToken
            pass.engine.updateFocusTimestamp(for: newNode.id, in: pass.wsId)
            arrival.activateWindowToken = wasEmpty && isTypingElsewhere(whenArriving: newToken) ? nil : newToken
            arrival.hasNewWindowArrival = true
            arrival.shouldStartScrollForNewWindow = !isTabLocalArrival
        }

        animateNewWindowArrivals(pass: pass, state: state, insertion: insertion, snapshot: snapshot)

        return arrival
    }

    private func loudArrivals(
        _ insertion: InsertionContext,
        pass: NiriLayoutPass,
        state: ViewportState,
        snapshot: NiriWorkspaceSnapshot,
        wasEmpty: Bool
    ) -> [WindowToken] {
        let tokens = insertion.newTokens.filter { !snapshot.quietArrivalTokens.contains($0) }
        guard !wasEmpty else { return tokens }
        let foreground = tokens.filter { !isBackgroundArrival($0) }
        if foreground.count < tokens.count, snapshot.hasCompletedInitialRefresh, snapshot.isActiveWorkspace {
            keepSelectedTabShown(pass: pass, state: state, insertion: insertion)
        }
        return foreground
    }

    private func keepSelectedTabShown(
        pass: NiriLayoutPass,
        state: ViewportState,
        insertion: InsertionContext
    ) {
        guard let selectedNodeId = state.selectedNodeId,
              let selectedNode = pass.engine.findNode(by: selectedNodeId, in: pass.wsId),
              let column = pass.engine.column(of: selectedNode),
              column.windowNodes.contains(where: { insertion.tabLocalTokens.contains($0.token) })
        else { return }
        pass.engine.activateWindow(selectedNodeId, in: pass.wsId)
    }

    private func activateTabLocalWindow(
        _ node: NiriNode,
        pass: NiriLayoutPass,
        state: inout ViewportState,
        viewOrigin: CGFloat?
    ) {
        guard let column = pass.engine.column(of: node),
              let columnIndex = pass.engine.columnIndex(of: column, in: pass.wsId)
        else { return }

        if let window = node as? NiriWindow,
           let tileIndex = column.windowNodes.firstIndex(where: { $0 === window })
        {
            column.setActiveTileIdx(tileIndex)
            pass.engine.updateTabbedColumnVisibility(column: column)
        }

        state.activeColumnIndex = columnIndex
        state.activatePrevColumnOnRemoval = nil
        state.fullscreenViewportRestore = nil

        if let viewOrigin {
            restoreViewOrigin(viewOrigin, pass: pass, state: &state)
        } else {
            state.jumpOffset(to: state.viewOffset)
        }
    }

    private func restoreViewOrigin(_ viewOrigin: CGFloat, pass: NiriLayoutPass, state: inout ViewportState) {
        let columns = pass.engine.columns(in: pass.wsId)
        guard !columns.isEmpty else { return }
        resolvePrimaryContainerSpansIfNeeded(pass: pass)
        let activeColumnIndex = state.activeColumnIndex.clamped(to: 0 ... columns.count - 1)
        state.activeColumnIndex = activeColumnIndex
        let activeContainerPosition = state.containerPosition(
            at: activeColumnIndex,
            containers: columns,
            gap: pass.gap,
            sizeKeyPath: pass.primarySpanKeyPath
        )
        state.offsetViewport(by: viewOrigin - activeContainerPosition - state.viewOffset)
    }

    private func activateFirstArrival(
        _ newNode: NiriWindow,
        pass: NiriLayoutPass,
        state: inout ViewportState,
        excludedTokens: Set<WindowToken>
    ) {
        if pass.engine.singleWindowLayoutContext(
            in: pass.wsId,
            excluding: excludedTokens
        ) != nil {
            resetViewportForSingleWindowFit(state: &state)
            if let column = pass.engine.column(of: newNode),
               let durableIndex = pass.engine.columnIndex(of: column, in: pass.wsId)
            {
                state.activeColumnIndex = durableIndex
            }
        } else {
            pass.engine.ensureSelectionVisible(
                node: newNode,
                context: .init(
                    workspaceId: pass.wsId,
                    motion: .disabled,
                    workingFrame: pass.insetFrame,
                    gaps: pass.gap,
                    orientation: pass.orientation
                ),
                state: &state
            )
        }
    }

    private func animateNewWindowArrivals(
        pass: NiriLayoutPass,
        state: ViewportState,
        insertion: InsertionContext,
        snapshot: NiriWorkspaceSnapshot
    ) {
        let animatedNewTokens = insertion.newTokens.filter { !insertion.tabLocalTokens.contains($0) }
        if snapshot.hasCompletedInitialRefresh,
           snapshot.isActiveWorkspace,
           !animatedNewTokens.isEmpty
        {
            for token in animatedNewTokens {
                guard let window = pass.engine.findNode(for: token, in: pass.wsId),
                      !window.isHiddenInTabbedMode else { continue }

                window.animateMoveFrom(
                    displacement: CGPoint(x: 0, y: -16),
                    clock: pass.engine.animationClock,
                    config: pass.motion.scaled(pass.engine.windowMovementAnimationConfig),
                    displayRefreshRate: state.displayRefreshRate,
                    animated: pass.motion.animationsEnabled
                )
            }
        }
    }

    private func nativeArrivalToken(in newTokens: [WindowToken]) -> WindowToken? {
        guard let controller else { return nil }
        guard controller.workspaceManager.pendingFocusedToken == nil,
              controller.intentLedger.activeManagedRequest == nil,
              let token = controller.workspaceManager.nativeManagedFocusToken,
              newTokens.contains(token)
        else { return nil }
        return token
    }

    private func preferredArrivalToken(in newTokens: [WindowToken]) -> WindowToken? {
        guard newTokens.count > 1, let controller else { return newTokens.last }
        if let requested = newTokens.last(where: isRequestedArrival) { return requested }
        let handler = controller.axEventHandler
        guard let frontmostPID = handler.frontmostApplicationPIDProvider() else { return newTokens.last }
        return newTokens.last {
            handler.managedWindowTokenUsingCachedIdentity($0, matchesObservedPid: frontmostPID)
        } ?? newTokens.last
    }

    private func isBackgroundArrival(_ token: WindowToken) -> Bool {
        guard let controller,
              token.pid != getpid(),
              !isRequestedArrival(token),
              let frontmostPID = controller.axEventHandler.frontmostApplicationPIDProvider()
        else { return false }
        let handler = controller.axEventHandler
        let manager = controller.workspaceManager
        let frontmostAppHasFocus = if let focusedToken = manager.nativeManagedFocusToken {
            handler.managedWindowTokenUsingCachedIdentity(focusedToken, matchesObservedPid: frontmostPID)
        } else {
            frontmostPID != getpid() && manager.externalFocusIdentity?.pid == frontmostPID
        }
        return frontmostAppHasFocus
            && !handler.managedWindowTokenUsingCachedIdentity(token, matchesObservedPid: frontmostPID)
    }

    private func isTypingElsewhere(whenArriving token: WindowToken) -> Bool {
        guard let controller,
              let focusedToken = controller.workspaceManager.nativeManagedFocusToken,
              let focusedWorkspaceId = controller.workspaceManager.workspace(for: focusedToken),
              controller.activeWorkspace()?.id == focusedWorkspaceId
        else { return false }
        return isBackgroundArrival(token)
    }

    private func isRequestedArrival(_ token: WindowToken) -> Bool {
        controller?.workspaceManager.pendingFocusedToken == token
            || controller?.intentLedger.activeManagedRequest?.token == token
    }
}
