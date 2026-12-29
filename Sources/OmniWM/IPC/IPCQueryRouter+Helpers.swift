// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMAutomation
import OmniWMIPC

extension IPCQueryRouter {
    func workspaceBarWorkspace(from item: WorkspaceBarItem) -> IPCWorkspaceBarWorkspace {
        IPCWorkspaceBarWorkspace(
            id: item.id.uuidString,
            rawName: item.rawName,
            displayName: item.name,
            number: workspaceNumber(from: item.rawName),
            isFocused: item.isFocused,
            windows: item.windows.map(workspaceBarApp(from:))
        )
    }

    func workspaceBarApp(from item: WorkspaceBarWindowItem) -> IPCWorkspaceBarApp {
        IPCWorkspaceBarApp(
            id: IPCWindowOpaqueID.encode(token: item.id, sessionToken: sessionToken),
            appName: item.appName,
            bundleId: item.bundleId,
            isFocused: item.isFocused,
            windowCount: item.windowCount,
            allWindows: item.allWindows.map { window in
                IPCWorkspaceBarWindow(
                    id: IPCWindowOpaqueID.encode(token: window.id, sessionToken: sessionToken),
                    title: window.title,
                    isFocused: window.isFocused
                )
            }
        )
    }

    func workspaceBarScratchpad(from item: WorkspaceBarScratchpadItem) -> IPCWorkspaceBarScratchpad {
        IPCWorkspaceBarScratchpad(
            index: item.index,
            label: item.label,
            windows: item.windows.map(workspaceBarApp(from:)),
            isVisible: item.isVisible
        )
    }

    func displaySnapshot(
        from monitor: Monitor,
        currentMonitorId: Monitor.ID?,
        fields: Set<String>?,
        externallyClaimed: Bool = false
    ) -> IPCDisplayQuerySnapshot {
        let activeWorkspace = externallyClaimed ? nil : controller.workspaceManager.activeWorkspace(on: monitor.id)
        let gaps = controller.settings.gaps.resolved(for: monitor)
        return IPCDisplayQuerySnapshot(
            id: IPCQuerySelection.include("id", in: fields) ? IPCDisplayRef.identifier(monitor.id) : nil,
            name: IPCQuerySelection.include("name", in: fields) ? monitor.name : nil,
            isMain: IPCQuerySelection.include("is-main", in: fields) ? monitor.isMain : nil,
            isCurrent: IPCQuerySelection.include("is-current", in: fields) ? (currentMonitorId == monitor.id) : nil,
            frame: IPCQuerySelection.include("frame", in: fields) ? IPCRect(monitor.frame) : nil,
            visibleFrame: IPCQuerySelection.include("visible-frame", in: fields) ? IPCRect(monitor.visibleFrame) : nil,
            hasNotch: IPCQuerySelection.include("has-notch", in: fields) ? monitor.hasNotch : nil,
            orientation: IPCQuerySelection.include("orientation", in: fields)
                ? ipcDisplayOrientation(from: controller.settings.monitors.effectiveOrientation(for: monitor)) : nil,
            innerGap: IPCQuerySelection.include("inner-gap", in: fields) ? Double(gaps.innerGap) : nil,
            outerGapLeft: IPCQuerySelection.include("outer-gap-left", in: fields) ? Double(gaps.outerGapLeft) : nil,
            outerGapRight: IPCQuerySelection.include("outer-gap-right", in: fields) ? Double(gaps.outerGapRight) : nil,
            outerGapTop: IPCQuerySelection.include("outer-gap-top", in: fields) ? Double(gaps.outerGapTop) : nil,
            outerGapBottom: IPCQuerySelection
                .include("outer-gap-bottom", in: fields) ? Double(gaps.outerGapBottom) : nil,
            fullscreenUsesOuterGaps: IPCQuerySelection.include("fullscreen-uses-outer-gaps", in: fields)
                ? gaps.fullscreenUsesOuterGaps : nil,
            activeWorkspace: IPCQuerySelection.include("active-workspace", in: fields) ? activeWorkspace
                .map { IPCWorkspaceRef(
                    descriptor: $0,
                    settings: controller.settings
                ) } : nil,
            uuid: IPCQuerySelection.include("uuid", in: fields) ? monitor.displayUUID : nil,
            notch: IPCQuerySelection.include("notch", in: fields)
                ? monitor.notchRange.map { IPCSpan(start: Double($0.lowerBound), end: Double($0.upperBound)) } : nil,
            menuBarHeight: IPCQuerySelection.include("menu-bar-height", in: fields)
                ? Double(max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)) : nil,
            barFrames: IPCQuerySelection.include("bar-frames", in: fields)
                ? controller.workspaceBarManager.visibleBarFrames(on: monitor.id).map(IPCRect.init) : nil,
            reservedInsets: IPCQuerySelection.include("reserved-insets", in: fields)
                ? controller.workspaceBarReservedInsets(for: monitor).ipcInsets : nil,
            externallyClaimed: IPCQuerySelection.include("externally-claimed", in: fields) ? externallyClaimed : nil
        )
    }

    func matchesDisplayQuery(
        _ monitor: Monitor,
        selectors: IPCQuerySelectors,
        currentMonitorId: Monitor.ID?
    ) -> Bool {
        if let displaySelector = selectors.display,
           !IPCQuerySelection.matchesDisplaySelector(monitor: monitor, candidate: displaySelector)
        {
            return false
        }

        if selectors.main == true, !monitor.isMain {
            return false
        }

        if selectors.current == true, monitor.id != currentMonitorId {
            return false
        }

        return true
    }

    private func workspaceNumber(from rawName: String) -> Int? {
        WorkspaceIDPolicy.workspaceNumber(from: rawName)
    }

    private func ipcDisplayOrientation(from orientation: Monitor.Orientation) -> IPCDisplayOrientation {
        switch orientation {
        case .horizontal:
            .horizontal
        case .vertical:
            .vertical
        }
    }
}
