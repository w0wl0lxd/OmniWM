// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import TOML

// What one pass over a settings file finds. A file that load rejects has no decoded export, so it
// has no unknown keys and no clamped values: the load notice reports the rejection instead.
struct SettingsFileAnalysis {
    let export: SettingsExport?
    let unknownKeys: [UnknownTOMLKey]
    let clampedValues: [SettingsClampEntry]

    init(data: Data) {
        guard !data.isEmpty,
              let raw = try? TOMLDecoder().decode([String: TOMLNode].self, from: data),
              let export = try? SettingsTOMLCodec.decodeForLoad(data).export,
              (try? OverviewInputSettingsValidation.validate(
                  mouseButton: export.overview.mouseButton,
                  hyperTrigger: export.systemHyperTrigger,
                  hotkeyBindings: export.hotkeyBindings
              )) != nil,
              (try? GestureSettingsValidation.validate(export)) != nil
        else {
            self.export = nil
            unknownKeys = []
            clampedValues = []
            return
        }
        self.export = export
        unknownKeys = (try? SettingsTOMLCodec.unknownKeys(raw: raw, export: export)) ?? []
        clampedValues = SettingsClampReport.entries(in: raw)
    }
}
