// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// Runs the load-time checks on settings text without applying it or touching any file.
enum SettingsFileValidation {
    enum Verdict: Equatable {
        case valid
        case wouldMigrate
        case rejected(reason: String)
        case unsupportedVersion(reason: String)
    }

    static func verdict(for data: Data) -> Verdict {
        do {
            let result = try SettingsTOMLCodec.decodeForLoad(data)
            try OverviewInputSettingsValidation.validate(
                mouseButton: result.export.overview.mouseButton,
                hyperTrigger: result.export.systemHyperTrigger,
                hotkeyBindings: result.export.hotkeyBindings
            )
            try GestureSettingsValidation.validate(result.export)
            return result.migration == nil ? .valid : .wouldMigrate
        } catch {
            let reason = SettingsTOMLCodec.diagnosticDescription(for: error)
            if let codecError = error as? SettingsTOMLCodecError,
               case .unsupportedSchemaVersion = codecError
            {
                return .unsupportedVersion(reason: reason)
            }
            return .rejected(reason: reason)
        }
    }
}
