// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

extension WMController {
    func handleSessionStateChanged(surfaceScope: SessionSurfaceInvalidationScope) {
        pruneEdgePictures()
        intentLedger.cancelConfirmedWorkerRaise(unlessFocused: workspaceManager.nativeManagedFocusToken)
        axEventHandler.recheckVisibilityAfterFocusLoss()
        if let source = columnModeToast.source,
           workspaceManager.visibleWorkspaceId(on: source.monitorId) != source.workspaceId
        {
            columnModeToast.hide()
        }
        switch surfaceScope {
        case .full:
            surfaceReconciler.noteWorldChanged()
            windowSwitcherControllerStorage?.refreshWindows()
        case .border,
             .layoutEdge:
            surfaceReconciler.noteBorderChanged()
        case .title:
            surfaceReconciler.noteTitleChanged()
        }
        let changeSet = focusNotificationDispatcher.notifyFocusChangesIfNeeded()
        let selectionChanged = changeSet.workspaceChanged || changeSet.monitorChanged
        if selectionChanged {
            deferredNativeFullscreenFocus = nil
        }
        if statusBarRefreshIsEnabled {
            refreshStatusBar()
        }
        if let ipcApplicationBridge {
            if changeSet.focusChanged {
                ipcApplicationBridge.enqueueEvent(.focus)
            }
            if selectionChanged {
                ipcApplicationBridge.enqueueEvent(.activeWorkspace)
            }
            if changeSet.monitorChanged {
                ipcApplicationBridge.enqueueEvent(.focusedMonitor)
                ipcApplicationBridge.enqueueEvent(.displayChanged)
            }
        }
    }

    func cancelPendingFrameJobsForInvalidation(workspaceId: WorkspaceDescriptor.ID?) {
        var windows: [(pid: pid_t, windowId: Int)] = []
        if let workspaceId {
            workspaceManager.windowQueries.forEachToken(in: workspaceId) { windows.append(($0.pid, $0.windowId)) }
        } else {
            workspaceManager.windowQueries.forEachToken { windows.append(($0.pid, $0.windowId)) }
        }
        guard !windows.isEmpty else { return }
        axManager.cancelPendingFrameJobs(windows, reason: "invalidation")
    }
}
