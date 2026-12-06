// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

/// One widget lane of a display, edited as a comma-separated list of widget names.
struct ShellDesktopBarLaneField: View {
    let label: String
    let names: [String]
    let overridden: Bool
    let commit: ([String]) -> Void
    let reset: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    static func parse(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func text(_ names: [String]) -> String {
        names.joined(separator: ", ")
    }

    // An edit commits on Return and when the field loses focus. An unchanged list never commits,
    // so a field that shows the inherited names does not turn them into an override.
    private func submit() {
        let parsed = Self.parse(text)
        if parsed != names { commit(parsed) }
    }

    var body: some View {
        HStack {
            TextField(label, text: $text, prompt: Text("widget, widget"))
                .focused($focused)
                .onSubmit(submit)
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { submit() }
                }
            if overridden {
                ResetIconButton(title: String(localized: "Reset \(label) to Style default"), action: reset)
            } else {
                Text("Style default")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .onAppear { text = Self.text(names) }
        .onChange(of: names) { _, names in
            if !focused { text = Self.text(names) }
        }
    }
}
