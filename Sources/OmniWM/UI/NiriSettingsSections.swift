// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct NiriDefaultSpanSettingsSection: View {
    enum Mode {
        case useGlobal
        case auto
        case app
        case custom
    }

    let allowsGlobal: Bool
    var row: String?
    @Binding var mode: Mode
    @Binding var percent: Int

    var body: some View {
        Section("Default New Container Primary Span") {
            Picker("Span Mode", selection: $mode) {
                if allowsGlobal {
                    Text("Use Global").tag(Mode.useGlobal)
                }
                Text("Auto").tag(Mode.auto)
                Text("App’s Own Size").tag(Mode.app)
                Text("Custom").tag(Mode.custom)
            }
            .id("Span Mode")
            .pickerStyle(.segmented)
            .frame(maxWidth: allowsGlobal ? 460 : 360)
            .settingsField(
                allowsGlobal ? .monitorNiriOverrides : .niriDefaultContainerPrimarySpan,
                row: row,
                leaf: "defaultContainerPrimarySpan"
            )

            if mode == .custom {
                LabeledContent("Custom Span") {
                    HStack {
                        TextField("Custom Span", value: $percent, format: .number)
                            .id("Custom Span")
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 48)
                            .multilineTextAlignment(.trailing)
                        Text("%")
                            .foregroundStyle(.secondary)
                    }
                }
                .settingsField(
                    allowsGlobal ? .monitorNiriOverrides : .niriDefaultContainerPrimarySpan,
                    row: row,
                    leaf: "defaultContainerPrimarySpan"
                )
            }

            switch mode {
            case .useGlobal:
                SettingsCaption("Follows the span setting for All Displays.")
            case .auto:
                SettingsCaption(
                    "Auto divides the primary axis by the Visible Containers setting, or uses Preset 1 when that is Off."
                )
            case .app:
                SettingsCaption(
                    "A new window keeps its app’s width in a horizontal strip or height in a vertical strip. A window with an opening-size rule keeps its rule."
                )
            case .custom:
                SettingsCaption(
                    "New or claimed containers start at this primary span until you resize them."
                )
            }
        }
        .id("Default New Container Primary Span")
    }
}

struct NiriKeptSizesSettingsSection: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController

    var body: some View {
        Section("Kept Sizes") {
            Toggle("Keep Existing Window Sizes", isOn: Bindable(settings.niri).keepExistingWindowWidth)
                .id("Keep Existing Window Sizes")
                .settingsField(.niriKeepExistingWindowWidth)

            SettingsCaption(
                "A window already open when OmniWM first tiles it keeps its width in a horizontal strip or height in a vertical strip."
            )

            Toggle("Keep Size When Pulling Out or Gathering", isOn: Bindable(settings.niri).keepSizeOnUnstack)
                .id("Keep Size When Pulling Out or Gathering")
                .settingsField(.niriKeepSizeOnUnstack)
                .onChange(of: settings.niri.keepSizeOnUnstack) {
                    controller.applyNiriStripPolicies()
                }

            SettingsCaption(
                "A window moved out of a stack, or gathered into a new column, takes the size of the column it came from."
            )

            Toggle(
                "Keep Sizes When Moving a Workspace to Another Display",
                isOn: Bindable(settings.niri).keepSizesOnDisplayMove
            )
            .id("Keep Sizes When Moving a Workspace to Another Display")
            .settingsField(.niriKeepSizesOnDisplayMove)
            .onChange(of: settings.niri.keepSizesOnDisplayMove) {
                controller.applyNiriStripPolicies()
            }

            Toggle("Keep Sizes When Layout Settings Change", isOn: Bindable(settings.niri).keepSizesOnSettingsChange)
                .id("Keep Sizes When Layout Settings Change")
                .settingsField(.niriKeepSizesOnSettingsChange)

            SettingsCaption(
                "Changing Visible Containers or the default span leaves open columns as they are."
            )
        }
        .id("Kept Sizes")
    }
}
