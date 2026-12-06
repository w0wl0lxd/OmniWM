// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

enum ColumnAction: Equatable, Hashable {
    case moveToFirst
    case moveToLast
    case moveToIndex(Int)
    case moveToWorkspace(Int)
    case moveToWorkspaceUp
    case moveToWorkspaceDown
    case moveToMonitor(Direction)
    case toggleTabbed
}

extension ColumnAction {
    func actionDisplayName() -> LocalizedStringResource {
        switch self {
        case let .moveToWorkspace(idx): LocalizedStringResource(
                "command.column.moveToWorkspace", defaultValue: "Move Focused Column to Workspace \(idx + 1)",
                table: "Commands", bundle: .omniWM
            )
        case .moveToWorkspaceUp: LocalizedStringResource(
                "command.column.moveToWorkspaceUp", defaultValue: "Move Focused Column to Workspace Up",
                table: "Commands",
                bundle: .omniWM
            )
        case .moveToWorkspaceDown: LocalizedStringResource(
                "command.column.moveToWorkspaceDown", defaultValue: "Move Focused Column to Workspace Down",
                table: "Commands",
                bundle: .omniWM
            )
        case let .moveToMonitor(direction): Self.moveToMonitorTitle(direction)
        case .moveToFirst: LocalizedStringResource(
                "command.column.moveToFirst", defaultValue: "Move Focused Column to First Position", table: "Commands",
                bundle: .omniWM
            )
        case .moveToLast: LocalizedStringResource(
                "command.column.moveToLast", defaultValue: "Move Focused Column to Last Position", table: "Commands",
                bundle: .omniWM
            )
        case let .moveToIndex(idx): LocalizedStringResource(
                "command.column.moveToIndex", defaultValue: "Move Focused Column to Position \(idx)", table: "Commands",
                bundle: .omniWM
            )
        case .toggleTabbed: LocalizedStringResource(
                "command.column.toggleTabbed", defaultValue: "Toggle Tabbed Mode for Focused Column", table: "Commands",
                bundle: .omniWM
            )
        }
    }

    private static func moveToMonitorTitle(_ direction: Direction) -> LocalizedStringResource {
        switch direction {
        case .left: LocalizedStringResource(
                "command.column.moveToMonitor.left", defaultValue: "Move Focused Column to Monitor on Left",
                table: "Commands", bundle: .omniWM
            )
        case .right: LocalizedStringResource(
                "command.column.moveToMonitor.right", defaultValue: "Move Focused Column to Monitor on Right",
                table: "Commands", bundle: .omniWM
            )
        case .up: LocalizedStringResource(
                "command.column.moveToMonitor.up", defaultValue: "Move Focused Column to Monitor Above",
                table: "Commands", bundle: .omniWM
            )
        case .down: LocalizedStringResource(
                "command.column.moveToMonitor.down", defaultValue: "Move Focused Column to Monitor Below",
                table: "Commands", bundle: .omniWM
            )
        }
    }

    func ipcCommandName() -> IPCCommandName? {
        switch self {
        case .moveToFirst:
            .column(.moveToFirst)
        case .moveToLast:
            .column(.moveToLast)
        case .moveToIndex:
            .column(.moveToIndex)
        case .moveToWorkspace:
            .column(.moveToWorkspace)
        case .moveToWorkspaceUp:
            .column(.moveToWorkspaceUp)
        case .moveToWorkspaceDown:
            .column(.moveToWorkspaceDown)
        case .moveToMonitor:
            .column(.moveToMonitor)
        case .toggleTabbed:
            .column(.toggleTabbed)
        }
    }

    var compatibility: LayoutCompatibility {
        switch self {
        case .moveToFirst,
             .moveToLast,
             .moveToIndex,
             .moveToWorkspace,
             .moveToWorkspaceUp,
             .moveToWorkspaceDown,
             .moveToMonitor,
             .toggleTabbed:
            .niri
        }
    }
}
