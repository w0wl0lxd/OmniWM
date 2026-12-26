// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct HotkeySettingsPage<Controls: View, Results: View>: View {
    let subtitle: String
    @ViewBuilder let controls: () -> Controls
    @ViewBuilder let results: () -> Results

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SettingsCaption(subtitle)
                    .padding(.bottom, 16)
                ForEach(sections: controls()) { section in
                    header(section)
                    rows(section)
                }
                ForEach(sections: results()) { section in
                    header(section)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        rows(section)
                    }
                }
            }
            .labeledContentStyle(AlignedSettingsLabelStyle())
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func header(_ section: SectionConfiguration) -> some View {
        ForEach(section.header) { header in
            header
                .font(.headline)
                .padding(.bottom, 8)
        }
    }

    private func rows(_ section: SectionConfiguration) -> some View {
        let firstID = section.content.first?.id
        let lastID = section.content.last?.id
        return ForEach(section.content) { row in
            let first = row.id == firstID
            let last = row.id == lastID
            row
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background {
                    UnevenRoundedRectangle(
                        topLeadingRadius: first ? 10 : 0,
                        bottomLeadingRadius: last ? 10 : 0,
                        bottomTrailingRadius: last ? 10 : 0,
                        topTrailingRadius: first ? 10 : 0
                    )
                    .fill(Color(nsColor: .controlBackgroundColor))
                }
                .overlay(alignment: .bottom) {
                    if !last { Divider().padding(.horizontal, 12) }
                }
                .padding(.bottom, last ? 20 : 0)
        }
    }
}

private struct AlignedSettingsLabelStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            configuration.label
            Spacer(minLength: 16)
            configuration.content
        }
    }
}

struct HotkeySearchSection: View {
    @Binding var query: String
    @Binding var filter: HotkeySettingsDisplayModel.Filter
    let count: Int

    private var resultLabel: String {
        switch count {
        case 0: "No matching hotkeys."
        case 1: "1 result"
        default: "\(count) results"
        }
    }

    var body: some View {
        Section("Shortcuts") {
            HStack(spacing: 8) {
                TextField("Command, shortcut, or scope", text: $query)
                    .id("Command, shortcut, or scope")
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search hotkeys")
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Label("Clear search", systemImage: "xmark.circle.fill")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Clear search")
                    .accessibilityLabel("Clear hotkey search")
                }
                Picker("Show shortcuts", selection: $filter) {
                    ForEach(HotkeySettingsDisplayModel.Filter.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
                .accessibilityLabel("Show shortcuts")
            }
            HStack {
                Text(resultLabel)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                if filter != .all || !query.isEmpty {
                    Button("Clear filters") {
                        filter = .all
                        query = ""
                    }
                    .buttonStyle(.link)
                }
            }
            if filter == .assigned || filter == .unassigned {
                SettingsCaption("Assignment refers to the main shortcut. A command can also have a mode key.")
            }
            if filter == .all, query.isEmpty {
                SettingsCaption(
                    "Try Ctrl+Opt+Space to find a shortcut. Click a shortcut, then press keys or an extra mouse button. Buttons used by System Hyper or Overview must be unassigned there first."
                )
                SettingsCaption(HotkeyBindingRow.secureInputTip)
            }
        }
        .id("Shortcuts")
    }
}
