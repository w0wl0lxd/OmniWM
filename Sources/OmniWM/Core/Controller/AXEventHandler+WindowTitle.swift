// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension AXEventHandler {
    func handleWindowTitleChanged(windowId: UInt32, pid: pid_t) {
        guard let controller else { return }
        let isSystemSettings = pid == AppAXContextRegistry.systemSettingsPid
        defer { if isSystemSettings { controller.serviceLifecycleManager.updateDisplaySettingsPage() } }
        guard let resolved = resolveTitleEventTarget(windowId: windowId, pid: pid, controller: controller) else {
            if isSystemSettings { AXWindowService.invalidateCachedTitle(windowId: windowId) }
            return
        }
        AXWindowService.invalidateCachedTitle(windowId: windowId)
        let appInfo = controller.appInfoCache.hasCachedInfo(for: resolved.token.pid)
            ? controller.appInfoCache.info(for: resolved.token.pid) : nil
        let bundleId = appInfo?.bundleId
            ?? controller.workspaceManager.managedReplacementMetadata(for: resolved.token)?.bundleId
        let needsRuleReevaluation = controller.windowRuleEngine.needsTitleReevaluation(
            for: bundleId, appName: appInfo?.name
        )
        let effectiveScope = Self.resolvedTitleSurfaceScope(
            resolved.surfaceScope,
            for: resolved.token,
            needsRuleReevaluation: needsRuleReevaluation,
            controller: controller
        )
        if let title = resolved.windowServerTitle ?? windowTitleProvider(windowId) {
            let changed = controller.workspaceManager.updateManagedReplacementTitle(
                title, for: resolved.token, barsOnly: resolved.surfaceScope == .bars
            )
            if changed {
                controller.publishWindowTitleChangedIfOmittedFromWorkspaceBars(
                    for: resolved.token,
                    bundleId: bundleId
                )
            }
            func publish(_ observer: ConfigScriptEventObservers) {
                observer.titleChanged(title, for: resolved.token, metadataChanged: changed, controller: controller)
            }
            if let client = ConfigScriptEventObservers.borrowRegistration(&scriptWindowTitleObserver, publish) {
                publish(client)
            }
        }
        if effectiveScope == .full {
            controller.surfaceReconciler.noteInvalidation(.full)
        } else {
            controller.surfaceReconciler.noteTitleInvalidation(effectiveScope)
        }
        if needsRuleReevaluation {
            scheduleWindowRuleReevaluationIfNeeded(targets: [.window(resolved.token)])
        }
    }

    private struct ResolvedTitleTarget {
        let token: WindowToken
        let windowServerTitle: String?
        let surfaceScope: SessionSurfaceInvalidationScope
    }

    private func resolveTitleEventTarget(
        windowId: UInt32,
        pid: pid_t,
        controller: WMController
    ) -> ResolvedTitleTarget? {
        let axToken = WindowToken(pid: pid, windowId: Int(windowId))
        if let scope = Self.titleSurfaceScope(for: axToken, controller: controller) {
            return ResolvedTitleTarget(token: axToken, windowServerTitle: nil, surfaceScope: scope)
        }
        guard case let .exact(resolvedToken, windowInfo) = resolveWindowServerIdentity(windowId),
              let scope = Self.titleSurfaceScope(for: resolvedToken, controller: controller)
        else {
            return nil
        }
        return ResolvedTitleTarget(token: resolvedToken, windowServerTitle: windowInfo.title, surfaceScope: scope)
    }

    private static func resolvedTitleSurfaceScope(
        _ baseScope: SessionSurfaceInvalidationScope,
        for token: WindowToken,
        needsRuleReevaluation: Bool,
        controller: borrowing WMController
    ) -> SessionSurfaceInvalidationScope {
        guard baseScope == .full else { return baseScope }
        guard !needsRuleReevaluation else { return .full }
        let manager = controller.workspaceManager
        guard let workspaceId = manager.workspace(for: token),
              !manager.animationDriver.hasMotion(in: workspaceId),
              manager.nativeFullscreenOriginalToken(forCurrentToken: token) == nil,
              !controller.axManager.hasLedgerFrameWrite(for: token.windowId),
              !manager.monitors.isEmpty,
              let monitor = manager.monitor(for: workspaceId),
              manager.visibleWorkspaceId(on: monitor.id) != nil
        else { return .full }
        let refresh = controller.layoutRefreshController
        guard !refresh.isRefreshQueued, !refresh.workspaceSwipe.hasPresentation,
              !refresh.hasPendingRevealTransaction(for: token.windowId)
        else { return .full }
        return .border
    }

    private static func titleSurfaceScope(
        for token: WindowToken, controller: borrowing WMController
    ) -> SessionSurfaceInvalidationScope? {
        let manager = controller.workspaceManager
        guard let parkedWorkspace = manager.withEntry(token, { entry -> WorkspaceDescriptor.ID? in
            guard entry.hiddenState?.workspaceInactive == true, entry.layoutReason == .standard,
                  entry.lifecyclePhase != .replacing, !entry.observedState.isNativeSuppressed,
                  case .external = entry.target
            else { return nil }
            return entry.workspaceId
        }) else { return nil }
        guard let parkedWorkspace,
              manager.isWorkspaceOutsideVisibleSessions(parkedWorkspace),
              !manager.animationDriver.hasMotion(in: parkedWorkspace),
              manager.nativeFullscreenOriginalToken(forCurrentToken: token) == nil,
              !manager.isScratchpadToken(token),
              !controller.axManager.hasLedgerFrameWrite(for: token.windowId)
        else { return .full }
        let refresh = controller.layoutRefreshController
        guard !refresh.isRefreshQueued, !refresh.workspaceSwipe.hasPresentation,
              !refresh.hasPendingRevealTransaction(for: token.windowId)
        else { return .full }
        return .bars
    }
}
