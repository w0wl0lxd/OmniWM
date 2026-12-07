// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WorkspaceNavigationHandler {
    @discardableResult
    func reorderActiveWorkspace(by offset: Int) -> Bool {
        guard let controller,
              let workspaceId = controller.activeWorkspace()?.id,
              let neighbourId = controller.workspaceManager.reorderWorkspace(workspaceId, by: offset)
        else { return false }
        controller.refreshStatusBar()
        controller.layoutRefreshController.requestRelayout(
            reason: .workspaceConfigChanged,
            affectedWorkspaceIds: [workspaceId, neighbourId]
        )
        controller.ipcApplicationBridge?.enqueueEvent(.activeWorkspace)
        return true
    }
}
