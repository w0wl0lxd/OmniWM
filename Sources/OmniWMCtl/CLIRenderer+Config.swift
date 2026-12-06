// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

extension CLIRenderer {
    static func formattedConfig(_ payload: IPCConfigResult, format: CLIOutputFormat) -> String {
        var rows = [
            ["action", payload.action.rawValue],
            ["outcome", payload.outcome.rawValue],
            ["file", payload.filePath],
            ["schema-version", payload.schemaVersion.map(String.init) ?? "-"],
            ["writes-blocked", payload.writesBlocked ? "true" : "false"],
            ["applied", payload.applied ? "true" : "false"],
            ["reason", payload.reason ?? "-"]
        ]
        rows += payload.unknownKeys.map { key in
            ["unknown-key", key.suggestion.map { "\(key.path) (did you mean \($0)?)" } ?? key.path]
        }
        rows += payload.clampedValues.map { value in
            ["clamped-value", "\(value.key) = \(value.value), applied as \(value.applied)"]
        }
        rows += payload.issues.map { issue in
            ["issue-\(issue.severity)", "\(issue.id): \(issue.message)"]
        }
        return CLITableRenderer.formatRows(headers: ["FIELD", "VALUE"], rows: rows, format: format)
    }

    static func formattedConfigActions(_ actions: [IPCConfigActionDescriptor]) -> [[String]] {
        actions.map { [$0.path, $0.summary, "config"] }
    }
}
