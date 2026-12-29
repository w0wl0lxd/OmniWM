// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

extension CLIRenderer {
    static func formattedUnmanagedWindows(
        _ payload: IPCUnmanagedWindowsQueryResult,
        format: CLIOutputFormat
    ) -> String {
        let rows = payload.windows.map { window in
            [
                String(window.pid),
                String(window.windowId),
                window.app?.name ?? "-",
                String(window.level),
                window.subrole ?? "-",
                window.disposition.rawValue,
                window.reason
            ]
        }

        return CLITableRenderer.formatRows(
            headers: ["PID", "WINDOW", "APP", "LEVEL", "SUBROLE", "DISPOSITION", "REASON"],
            rows: rows,
            format: format
        )
    }

    static func formattedQueries(_ payload: IPCQueriesQueryResult, format: CLIOutputFormat) -> String {
        let rows = payload.queries.map { query in
            [
                query.name.rawValue,
                query.summary,
                dashIfEmpty(query.selectors.map(\.name.flag).joined(separator: ", ")),
                dashIfEmpty(query.fields.joined(separator: ", "))
            ]
        }

        return CLITableRenderer.formatRows(
            headers: ["NAME", "SUMMARY", "SELECTORS", "FIELDS"],
            rows: rows,
            format: format
        )
    }

    static func formattedRuleActions(
        _ payload: IPCRuleActionsQueryResult,
        format: CLIOutputFormat
    ) -> String {
        let rows = payload.ruleActions.map { descriptor in
            [
                descriptor.path,
                descriptor.summary,
                dashIfEmpty(descriptor.arguments.joined(separator: ", ")),
                dashIfEmpty(
                    descriptor.options.map { option in
                        if let valuePlaceholder = option.valuePlaceholder {
                            return "\(option.flag) \(valuePlaceholder)"
                        }
                        return option.flag
                    }
                    .joined(separator: ", ")
                )
            ]
        }

        return CLITableRenderer.formatRows(
            headers: ["PATH", "SUMMARY", "ARGUMENTS", "OPTIONS"],
            rows: rows,
            format: format
        )
    }

    static func formattedCommands(_ payload: IPCCommandsQueryResult, format: CLIOutputFormat) -> String {
        let commandRows = payload.commands.map {
            [$0.path, $0.summary, $0.layoutCompatibility.rawValue]
        }
        let workspaceRows = payload.workspaceActions.map { [$0.path, $0.summary, "workspace"] }
        let windowRows = payload.windowActions.map { [$0.path, $0.summary, "window"] }
        let windowMarkRows = payload.windowMarkActions.map { [$0.path, $0.summary, "window-mark"] }
        let windowGatherRows = payload.windowGatherActions.map { [$0.path, $0.summary, "window-gather"] }
        let dwindleRows = payload.dwindleActions.map { [$0.path, $0.summary, "dwindle"] }
        let shellRows = payload.shellActions.map { [$0.path, $0.summary, "shell"] }

        return CLITableRenderer.formatRows(
            headers: ["PATH", "SUMMARY", "SURFACE"],
            rows: commandRows + workspaceRows + windowRows + windowMarkRows + windowGatherRows + dwindleRows +
                shellRows,
            format: format
        )
    }

    static func formattedSubscriptions(
        _ payload: IPCSubscriptionsQueryResult,
        format: CLIOutputFormat
    ) -> String {
        let rows = payload.subscriptions.map { subscription in
            [subscription.channel.rawValue, subscription.resultKind.rawValue, subscription.summary]
        }
        return CLITableRenderer.formatRows(headers: ["CHANNEL", "RESULT", "SUMMARY"], rows: rows, format: format)
    }

    static func formattedCapabilities(
        _ payload: IPCCapabilitiesQueryResult,
        format: CLIOutputFormat
    ) -> String {
        let rows = [
            ["protocol-version", String(payload.protocolVersion)],
            ["app-version", payload.appVersion ?? "-"],
            ["authorization-required", payload.authorizationRequired ? "true" : "false"],
            ["window-id-scope", payload.windowIdScope],
            ["queries", String(payload.queries.count)],
            ["commands", String(payload.commands.count)],
            ["rule-actions", String(payload.ruleActions.count)],
            ["capture-actions", String(payload.captureActions.count)],
            ["workspace-actions", String(payload.workspaceActions.count)],
            ["window-actions", String(payload.windowActions.count)],
            ["window-mark-actions", String(payload.windowMarkActions.count)],
            ["window-gather-actions", String(payload.windowGatherActions.count)],
            ["dwindle-actions", String(payload.dwindleActions.count)],
            ["shell-actions", String(payload.shellActions.count)],
            ["subscriptions", String(payload.subscriptions.count)]
        ]

        return CLITableRenderer.formatRows(headers: ["CAPABILITY", "VALUE"], rows: rows, format: format)
    }

    static func formattedWindowMarks(
        _ payload: IPCWindowMarksResult,
        format: CLIOutputFormat
    ) -> String {
        let rows = payload.marks.map { mark in
            [
                mark.name,
                dashIfEmpty(mark.id),
                mark.workspace.displayName,
                mark.app.name,
                dashIfEmpty(mark.title ?? "")
            ]
        }
        return CLITableRenderer.formatRows(
            headers: ["MARK", "ID", "WORKSPACE", "APP", "TITLE"],
            rows: rows,
            format: format
        )
    }

    static func formattedWindowGather(
        _ payload: IPCWindowGatherResult,
        format: CLIOutputFormat
    ) -> String {
        let table = CLITableRenderer.formatRows(
            headers: ["ID", "STATUS", "REASON"],
            rows: payload.windows.map { [$0.windowId, $0.status.rawValue, $0.reason?.rawValue ?? "-"] },
            format: format
        )
        guard format == .table || format == .text else { return table }
        let destination = payload.workspace.map { " on \($0.displayName)" } ?? ""
        let reason = payload.reason.map { ": \($0.rawValue)" } ?? ""
        return "\(payload.outcome.rawValue)\(destination)\(reason)\n\(table)"
    }

    static func formattedShellWidgets(
        _ payload: IPCShellWidgetsQueryResult,
        format: CLIOutputFormat
    ) -> String {
        let table = CLITableRenderer.formatRows(
            headers: ["WIDGET", "STATE", "PLACEMENTS", "SOURCE", "ERROR"],
            rows: payload.widgets.map { widget in
                [
                    widget.name,
                    widget.state,
                    dashIfEmpty(widget.placements.joined(separator: ", ")),
                    widget.source,
                    dashIfEmpty(widget.error ?? "")
                ]
            },
            format: format
        )
        let problems = payload.problems + payload.widgets.flatMap { widget in
            widget.problems.map { "\(widget.name): \($0)" }
        }
        guard format == .table || format == .text, !problems.isEmpty else { return table }
        return ([table, "", "Problems:"] + problems.map { "  \($0)" }).joined(separator: "\n")
    }

    static func formattedShellRender(_ payload: IPCShellRenderResult) -> String {
        let size = payload.pixels.map { "\(CLIStateRenderer.sizeDescription($0)) pixels" }
        return ([payload.error, size].compactMap(\.self) + payload.problems)
            .map(CLITableRenderer.sanitizedCell)
            .joined(separator: "\n")
    }

    static func formattedDwindleTree(
        _ payload: IPCDwindleTreeQueryResult,
        format: CLIOutputFormat
    ) -> String {
        guard let tree = payload.tree else {
            return payload.tooLarge ? "dwindle tree too large" : "no dwindle tree"
        }
        let table = CLITableRenderer.formatRows(
            headers: ["KIND", "ORIENTATION", "RATIO", "ACTIVE", "MEMBERS"],
            rows: tree.nodes.map { node in
                [
                    node.kind.rawValue,
                    node.orientation?.rawValue ?? "-",
                    node.ratio.map { String(format: "%.2f", $0) } ?? "-",
                    node.active.map(String.init) ?? "-",
                    dashIfEmpty(node.members?.joined(separator: ", ") ?? "")
                ]
            },
            format: format
        )
        guard format == .table || format == .text else { return table }
        let preselect = tree.preselect.map { ", preselect \($0.rawValue)" } ?? ""
        let workspace = payload.workspace?.displayName ?? tree.workspaceId
        return "\(workspace): revision \(tree.revision)\(preselect)\n\(table)"
    }

    private static func dashIfEmpty(_ value: String) -> String {
        value.isEmpty ? "-" : value
    }
}
