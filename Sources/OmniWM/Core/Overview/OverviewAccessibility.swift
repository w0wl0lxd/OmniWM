// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct OverviewAccessibilityWindow: Hashable {
    let handle: WindowHandle
    let label: String
    let isSelected: Bool
}

struct OverviewAccessibilitySection: Hashable {
    let workspaceId: WorkspaceDescriptor.ID
    let label: String
    let isActive: Bool
    let windows: [OverviewAccessibilityWindow]

    var value: String? {
        isActive ? String(localized: "Active") : nil
    }
}

enum OverviewAccessibility {
    static func sections(in layout: OverviewLayout, selection: OverviewSelection?) -> [OverviewAccessibilitySection] {
        layout.workspaceSections.map { section in
            OverviewAccessibilitySection(
                workspaceId: section.workspaceId,
                label: section.name,
                isActive: section.isActive,
                windows: section.windows.filter { $0.matchesSearch && $0.isDisplayed }.map { window in
                    OverviewAccessibilityWindow(
                        handle: window.handle,
                        label: windowLabel(appName: window.appName, title: window.title),
                        isSelected: selection == .window(window.handle)
                    )
                }
            )
        }
    }

    static func windowLabel(appName: String, title: String) -> String {
        title.isEmpty ? appName : String(localized: "\(appName), \(title)")
    }

    static func announcement(
        from previous: OverviewSelection?,
        to next: OverviewSelection?,
        in layout: OverviewLayout
    ) -> String? {
        guard let target = workspaceId(of: next, in: layout), target != workspaceId(of: previous, in: layout),
              let section = layout.workspaceSections.first(where: { $0.workspaceId == target })
        else { return nil }
        return String(localized: "Workspace \(section.name)")
    }

    private static func workspaceId(of selection: OverviewSelection?, in layout: OverviewLayout) -> WorkspaceDescriptor
        .ID?
    {
        switch selection {
        case let .window(handle): layout.window(for: handle)?.workspaceId
        case let .workspace(id): id
        case .newWorkspace,
             nil: nil
        }
    }
}
