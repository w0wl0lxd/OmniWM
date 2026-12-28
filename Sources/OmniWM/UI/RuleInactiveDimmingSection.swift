// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct RuleInactiveDimmingSection: View {
    @Binding var draft: AppRuleDraft
    var row: String?

    var body: some View {
        Section("Dim Inactive Windows") {
            Toggle("Keep Matching Windows Bright", isOn: $draft.exemptFromInactiveDimming)
                .settingsField(.appRules, row: row, leaf: "exemptFromInactiveDimming")
            SettingsCaption("Matching windows keep their full brightness while Dim Inactive Windows is on.")
        }
    }
}

struct RuleParkingOcclusionSection: View {
    @Binding var draft: AppRuleDraft
    var row: String?

    var body: some View {
        Section("Workspace Parking & Screen Share") {
            Toggle("Keep Matching Windows Unoccluded While Parked", isOn: $draft.exemptFromParkingOcclusion)
                .settingsField(.appRules, row: row, leaf: "exemptFromParkingOcclusion")
            SettingsCaption(
                "Reserves an uncovered 1 pt corner pixel while parked off-workspace so live screen share and video streams do not freeze under macOS App Nap."
            )
        }
    }
}
