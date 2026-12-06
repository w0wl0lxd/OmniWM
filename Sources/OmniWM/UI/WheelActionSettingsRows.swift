// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct WheelActionSettingsRows: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Picker("Wheel: switch workspace", selection: Bindable(settings.gestures).wheelWorkspaceModifier) {
            ForEach(WorkspaceBarRevealModifier.allCases, id: \.self) { modifier in
                Text(modifier.localizedDisplayName).tag(modifier)
            }
        }
        .id("Wheel: switch workspace")
        Picker("Wheel: move column to workspace", selection: Bindable(settings.gestures).wheelMoveColumnModifier) {
            ForEach(WorkspaceBarRevealModifier.allCases, id: \.self) { modifier in
                Text(modifier.localizedDisplayName).tag(modifier)
            }
        }
        .id("Wheel: move column to workspace")
        Stepper(
            value: Bindable(settings.gestures).wheelActionCooldownMs,
            in: GestureSettings.wheelActionCooldownRange,
            step: 25
        ) {
            Text("Wheel action cooldown: \(settings.gestures.wheelActionCooldownMs) ms")
        }
        .id("Wheel action cooldown")
        SettingsCaption(
            localized: "Hold the chosen modifier and turn the mouse wheel to switch workspace or move the focused column to the next or previous workspace. One tick runs per cooldown. Off by default. The mouse scroll modifier above keeps priority when both match."
        )
    }
}
