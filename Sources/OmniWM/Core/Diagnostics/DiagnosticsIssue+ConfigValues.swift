// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// Text for the config value issues: unknown keys with a nearest-key hint, and clamped values.
extension DiagnosticsIssue {
    static func unknownKeyList(_ keyPaths: [String], suggestions: [String: String]) -> String {
        keyPaths.map { path in
            suggestions[path].map { "\(path) (did you mean \($0)?)" } ?? path
        }.joined(separator: ", ")
    }

    static func localizedUnknownKeyList(_ keyPaths: [String], suggestions: [String: String]) -> String {
        keyPaths.map { path in
            suggestions[path].map { String(localized: "\(path) (did you mean \($0)?)") } ?? path
        }.joined(separator: ", ")
    }

    static func clampedValueList(_ entries: [SettingsClampEntry]) -> String {
        entries.map { "\($0.key) = \($0.value), applied as \($0.applied)" }.joined(separator: ", ")
    }

    static func localizedClampedValueList(_ entries: [SettingsClampEntry]) -> String {
        entries.map { entry in
            String(localized: "\(entry.key) = \(entry.value), applied as \(entry.applied)")
        }.joined(separator: ", ")
    }
}
