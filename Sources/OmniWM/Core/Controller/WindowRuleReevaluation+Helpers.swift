// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WindowRuleReevaluation {
    func placementForReevaluatedWindow(
        _ window: RuleReevaluationWindow,
        structuralMatch: AXEventHandler.StructuralReplacementMatch?
    ) -> WorkspacePlacementResolution {
        controller.resolvedWorkspacePlacement(
            for: window.evaluation,
            axRef: window.axRef,
            existingEntry: window.existingEntry,
            structuralReplacementWorkspaceId: structuralMatch?.workspaceId,
            placementMode: window.mode,
            placementContext: WorkspacePlacementContext(
                origin: window.placementOrigin,
                createPlacementContext: window.createPlacementContext,
                fallbackWorkspaceId: controller.activeWorkspace()?.id,
                reevaluation: context
            )
        )
    }

    func updateTracking(_ window: RuleReevaluationWindow) {
        if window.existingEntry != nil {
            _ = controller.workspaceManager.updateAdmissionHints(
                window.admissionHints,
                for: window.token
            )
        }
        if window.existingEntry == nil {
            controller.axEventHandler.discardCreatePlacementContext(for: window.token.windowId)
        }
    }

    func updateGeometry(_ window: RuleReevaluationWindow, workspaceId: WorkspaceDescriptor.ID) {
        if let oldMode = window.existingEntry?.mode, oldMode != window.mode {
            _ = controller.transitionWindowMode(
                for: window.token,
                to: window.mode,
                preferredMonitor: controller.workspaceManager.monitor(for: workspaceId),
                observedFrame: window.admission.geometry?.frame
            )
        } else if window.mode == .floating {
            controller.seedFloatingGeometryIfNeeded(
                for: window.token,
                preferredMonitor: controller.workspaceManager.monitor(for: workspaceId),
                observedFrame: window.admission.geometry?.frame
            )
        }
    }

    func updateReplacementMetadata(_ window: RuleReevaluationWindow) {
        if let updatedEntry = controller.workspaceManager.entry(for: window.token) {
            _ = controller.workspaceManager.setManagedReplacementMetadata(
                window.updatedMetadata(for: updatedEntry), for: window.token
            )
        }
    }

    func batchedWindowServerInfo(
        for tokens: Set<WindowToken>
    ) async -> [WindowToken: Evidence]? {
        let windowIds = Set(tokens.compactMap { UInt32(exactly: $0.windowId) })
        guard !windowIds.isEmpty else { return nil }
        let infoByWindowId: [UInt32: WindowServerInfo]
        do {
            infoByWindowId = try await controller.axEventHandler.resolveWindowInfo(windowIds)
        } catch {
            DiagnosticsEventRecorder.shared.recordLifecycle(name: "rules.windowQuery.failed")
            return [:]
        }
        return tokens.reduce(into: [:]) { result, token in
            guard let windowId = UInt32(exactly: token.windowId),
                  let info = WMController.exactWindowServerInfo(infoByWindowId[windowId], for: token)
            else {
                return
            }
            result[token] = Evidence(windowInfo: info)
        }
    }
}
