// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension IPCAutomationManifest {
    public static let configActionDescriptors: [IPCConfigActionDescriptor] = [
        .init(
            path: "config status",
            summary: "Report the settings file path, schema version, last load outcome, unknown keys, clamped values, and blocked writes.",
            arguments: []
        ),
        .init(
            path: "config validate [--file <path>]",
            summary: "Decode a settings file in the running app without applying it; exits 1 and reports the reason when it is rejected. Defaults to the live settings file.",
            arguments: []
        ),
        .init(
            path: "config reload",
            summary: "Read the settings file now, ignoring the change check; a rejected file keeps the current settings.",
            arguments: []
        )
    ]
}
