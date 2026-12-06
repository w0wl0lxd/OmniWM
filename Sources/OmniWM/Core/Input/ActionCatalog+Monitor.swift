// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import OmniWMIPC

extension ActionCatalog {
    private static let workspaceMonitorMoveKeywords = ["display", "home monitor", "force", "runtime override"]
    private static let windowMonitorMoveKeywords = [
        "display", "adjacent monitor", "send window", "active workspace", "current workspace"
    ]

    static func appendMonitorFocusBindings(_ specs: inout [ActionSpec]) {
        specs.append(contentsOf: [
            IPCMonitorFocusCommand.next.actionSpec(),
            IPCMonitorFocusCommand.previous.actionSpec(),
            IPCMonitorFocusCommand.last.actionSpec(),
            IPCMonitorFocusCommand.left.actionSpec(),
            IPCMonitorFocusCommand.right.actionSpec(),
            IPCMonitorFocusCommand.up.actionSpec(),
            IPCMonitorFocusCommand.down.actionSpec()
        ])
    }

    static func appendWorkspaceMonitorBindings(_ specs: inout [ActionSpec]) {
        specs.append(contentsOf: [
            action(
                id: "moveWorkspaceToMonitor.left",
                command: .workspace(.moveWorkspaceToMonitor(.left)),
                category: .monitor,
                binding: .unassigned,
                keywords: workspaceMonitorMoveKeywords
            ),
            action(
                id: "moveWorkspaceToMonitor.right",
                command: .workspace(.moveWorkspaceToMonitor(.right)),
                category: .monitor,
                binding: .unassigned,
                keywords: workspaceMonitorMoveKeywords
            ),
            action(
                id: "moveWorkspaceToMonitor.up",
                command: .workspace(.moveWorkspaceToMonitor(.up)),
                category: .monitor,
                binding: .unassigned,
                keywords: workspaceMonitorMoveKeywords
            ),
            action(
                id: "moveWorkspaceToMonitor.down",
                command: .workspace(.moveWorkspaceToMonitor(.down)),
                category: .monitor,
                binding: .unassigned,
                keywords: workspaceMonitorMoveKeywords
            )
        ])
    }

    static func appendWindowMonitorBindings(_ specs: inout [ActionSpec]) {
        specs.append(contentsOf: [
            action(
                id: "moveWindowToMonitor.left",
                command: .workspace(.moveToMonitor(.left)),
                category: .monitor,
                binding: .unassigned,
                keywords: windowMonitorMoveKeywords
            ),
            action(
                id: "moveWindowToMonitor.next",
                command: .workspace(.moveToNextMonitor),
                category: .monitor,
                binding: .unassigned,
                keywords: windowMonitorMoveKeywords
            ),
            action(
                id: "moveWindowToMonitor.previous",
                command: .workspace(.moveToPreviousMonitor),
                category: .monitor,
                binding: .unassigned,
                keywords: windowMonitorMoveKeywords
            ),
            action(
                id: "moveWindowToMonitor.right",
                command: .workspace(.moveToMonitor(.right)),
                category: .monitor,
                binding: .unassigned,
                keywords: windowMonitorMoveKeywords
            ),
            action(
                id: "moveWindowToMonitor.up",
                command: .workspace(.moveToMonitor(.up)),
                category: .monitor,
                binding: .unassigned,
                keywords: windowMonitorMoveKeywords
            ),
            action(
                id: "moveWindowToMonitor.down",
                command: .workspace(.moveToMonitor(.down)),
                category: .monitor,
                binding: .unassigned,
                keywords: windowMonitorMoveKeywords
            )
        ])
    }

    static func appendColumnMonitorBindings(_ specs: inout [ActionSpec]) {
        let keywords = ["display", "adjacent monitor", "send column", "whole column"]
        for (suffix, direction) in [("left", Direction.left), ("right", .right), ("up", .up), ("down", .down)] {
            specs.append(
                action(
                    id: "moveColumnToMonitor.\(suffix)",
                    command: .column(.moveToMonitor(direction)),
                    category: .monitor,
                    binding: .unassigned,
                    visibility: .advanced,
                    keywords: keywords
                )
            )
        }
    }
}
