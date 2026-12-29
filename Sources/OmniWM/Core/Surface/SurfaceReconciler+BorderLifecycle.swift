// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SurfaceReconciler {
    func fadeFocusBorder(afterSwitchTo workspaceId: WorkspaceDescriptor.ID) {
        guard let controller, controller.settings.workspaces.focusBorderFadeIn,
              controller.motionPolicy.animationsEnabled, controller.settings.borders.enabled
        else { return }
        armWorkspaceBorderFade(afterSwitchTo: workspaceId, on: controller)
    }

    private func armWorkspaceBorderFade(
        afterSwitchTo workspaceId: WorkspaceDescriptor.ID,
        on controller: WMController
    ) {
        guard controller.activeWorkspace()?.id == workspaceId else { return }
        let manager = controller.workspaceManager
        guard let token = manager.pendingFocusedToken ?? manager.borderFocusToken,
              manager.workspace(for: token) == workspaceId
        else { return }
        pendingWorkspaceBorderFadeWorkspaceId = workspaceId
        pendingWorkspaceBorderFadeToken = token
        runBorderReconcile(forceOrdering: false, beforePreviewUncover: true)
    }

    func cancelWorkspaceBorderFade() {
        clearPendingWorkspaceBorderFade()
        borderApplier.cancelWorkspaceFade()
    }

    private func clearPendingWorkspaceBorderFade() {
        pendingWorkspaceBorderFadeToken = nil
        pendingWorkspaceBorderFadeWorkspaceId = nil
    }

    func applyBorderAndRestackPictures(
        _ desired: DesiredBorderSurface?,
        forceOrdering: Bool,
        refreshCornerRadii: Bool,
        beforePreviewUncover: Bool = false
    ) -> BorderSurfaceApplyResult {
        let fadeInDuration = pendingWorkspaceBorderFadeToken == nil
            ? nil : consumeWorkspaceBorderFade(for: desired, beforePreviewUncover: beforePreviewUncover)
        let outcome = borderApplier.apply(
            desired,
            forceOrdering: forceOrdering,
            refreshCornerRadii: refreshCornerRadii,
            fadeInDuration: fadeInDuration
        )
        controller?.niriEdgePictures.restackMountedPictures(forceOrdering: forceOrdering)
        return outcome
    }

    private func consumeWorkspaceBorderFade(
        for desired: DesiredBorderSurface?,
        beforePreviewUncover: Bool
    ) -> TimeInterval? {
        guard let token = pendingWorkspaceBorderFadeToken,
              let workspaceId = pendingWorkspaceBorderFadeWorkspaceId, let controller
        else { return nil }
        let manager = controller.workspaceManager
        let pendingFocus = manager.pendingFocusedToken
        if controller.activeWorkspace()?.id != workspaceId || manager.workspace(for: token) != workspaceId {
            clearPendingWorkspaceBorderFade()
        } else if desired?.token == token, pendingFocus == nil || pendingFocus == token {
            clearPendingWorkspaceBorderFade()
            guard desired?.presentation == nil, beforePreviewUncover || appliedScene.border?.token != token
                || appliedScene.border?.presentation != nil
            else { return nil }
            return controller.settings.workspaces.focusBorderFadeInDuration
        } else if pendingFocus != token {
            clearPendingWorkspaceBorderFade()
        }
        return nil
    }

    func hideNativeBorder(for token: WindowToken) {
        invalidateBorderBounds(for: token.windowId)
        guard let border = appliedScene.border, border.token == token, border.presentation == nil else { return }
        borderApplier.apply(nil, forceOrdering: false)
        appliedScene.border = nil
    }

    func cleanupBorder() {
        invalidateBorderBounds()
        clearPendingWorkspaceBorderFade()
        borderApplier.cleanup()
        appliedScene.border = nil
    }

    func cleanup() {
        overlayOrderCheckTask?.cancel()
        overlayOrderCheckTask = nil
        pendingOverlaySelection = nil
        reconcileScheduled = false
        forceOrderingOnNextReconcile = false
        pendingReconcileScope = nil
        pendingStatusBarBadgeRefresh = false
        restoreInactiveDimming()
        cleanupBorder()
        parkingEdgeMaskManager.removeAll()
        nativeFullscreenState.cleanup()
        appliedScene = .empty
        appliedWindowFlags = nil
        controller?.scriptLayoutObserver?.layoutBaseline = .waitingForServices
    }

    func ringWindowId(orderedAbove target: UInt32) -> UInt32? {
        borderApplier.ringWindowId(orderedAbove: target)
    }

    func restoreRingOrdering(above token: WindowToken) {
        borderApplier.restoreRingOrdering(above: token)
    }

    func noteInvalidation(_ scope: SessionSurfaceInvalidationScope) {
        switch scope {
        case .full:
            noteWorldChanged()
        case .bars:
            scheduleReconcile(.barsOnly)
        case .border:
            noteBorderChanged()
        case .title:
            noteTitleChanged()
        case .layoutEdge:
            noteLayoutEdgeChanged(refreshBadges: true)
        }
    }

    func noteLayoutEdgeChanged(refreshBadges: Bool) {
        let needsFullScene = !appliedScene.tabRails.isEmpty || controller?.hasNiriColumnSummaryConsumers == true
        if refreshBadges, !needsFullScene, statusBarSettings.workspaceBadgesEnabled {
            pendingStatusBarBadgeRefresh = true
        }
        scheduleReconcile(needsFullScene ? .fullScene : .borderOnly)
    }

    func reapplyParkingEdgeMasks() {
        parkingEdgeMaskManager.apply(appliedScene.parkingEdgeMasks)
    }
}
