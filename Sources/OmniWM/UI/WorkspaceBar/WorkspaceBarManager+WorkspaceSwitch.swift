// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WorkspaceBarManager {
    // An auto-hide bar with revealOnWorkspaceSwitch shows for a short hold after the active workspace of its
    // display changes. When the hold ends, the pointer rules and the hide delay take over.
    func revealForWorkspaceSwitches(_ bars: [DesiredBarSurface], settings: SettingsStore) {
        var monitorIds: Set<Monitor.ID> = []
        var revealed = false
        for bar in bars where bar.isRetained {
            let id = bar.monitor.id
            monitorIds.insert(id)
            let active = bar.snapshot.items.first(where: \.isFocused)?.id
            guard workspaceSwitches.didSwitch(on: id, to: active) else { continue }
            let resolved = settings.workspaceBar.resolved(for: bar.monitor)
            guard resolved.revealOnWorkspaceSwitch,
                  controller?.canAutoHideWorkspaceBar(on: bar.monitor, resolved: resolved) == true
            else { continue }
            autoHideState.hold(id)
            workspaceSwitchHolds.cancel(id)
            workspaceSwitchHolds.schedule(
                revealing: false,
                for: id,
                afterMilliseconds: WorkspaceBarWorkspaceSwitchTracker.holdMilliseconds
            ) { [weak self] in
                self?.endWorkspaceSwitchReveal(for: id)
            }
            revealed = true
        }
        workspaceSwitches.prune(keeping: monitorIds)
        if revealed {
            controller?.requestWorkspaceBarRefresh()
        }
    }

    func endWorkspaceSwitchReveal(for id: Monitor.ID) {
        autoHideState.release(id)
        guard let controller else { return }
        handleAutoHideMouseMoved(at: controller.currentMouseLocation())
    }
}
