// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct RuleMaximumSizeSection: View {
    @Binding var draft: AppRuleDraft

    var body: some View {
        Section("Maximum Size (Layout Constraint)") {
            Toggle("Maximum Width", isOn: $draft.maxWidthEnabled)
            if draft.maxWidthEnabled {
                HStack {
                    TextField("Width", value: $draft.maxWidth, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                    Text("px")
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("Maximum Height", isOn: $draft.maxHeightEnabled)
            if draft.maxHeightEnabled {
                HStack {
                    TextField("Height", value: $draft.maxHeight, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                    Text("px")
                        .foregroundStyle(.secondary)
                }
            }

            if let error = draft.maxSizeError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            SettingsCaption(localized: "Prevents the layout engine from sizing the window larger than these values.")
        }
    }
}

struct RuleOpenBehaviorSection: View {
    @Binding var draft: AppRuleDraft

    var body: some View {
        Section("Open Behavior") {
            Toggle("Open on Monitor", isOn: $draft.assignToMonitorEnabled)
            if draft.assignToMonitorEnabled {
                TextField("Monitor", text: $draft.assignToMonitor, prompt: Text("main, secondary, tertiary or a name"))
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("Open With Column Maximized", isOn: $draft.maximizeColumnEnabled)
            Toggle("Hide Focus Border", isOn: $draft.borderOff)

            SettingsCaption(
                localized: "A new matching window opens on the active workspace of that monitor. The maximized column applies only when the window first enters the Niri layout."
            )
        }
    }
}
