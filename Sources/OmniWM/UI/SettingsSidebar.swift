// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct SettingsSidebar: View {
    private enum SidebarSelection: Hashable {
        case section(SettingsSection)
        case searchResult(String)
    }

    @Bindable var navigation: SettingsNavigationModel
    var diagnosticsIssueCount = 0
    @FocusState private var isSearchFocused: Bool
    @State private var selectedResultID: String?

    var body: some View {
        let isSearching = !navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let results = isSearching ? SettingsSearchIndex.results(for: navigation.searchText) : []

        List(selection: selectionBinding(isSearching: isSearching, results: results)) {
            if !isSearching {
                ForEach(SettingsSectionGroup.allCases) { group in
                    Section(group.displayName) {
                        ForEach(group.sections) { section in
                            Label(section.displayName, systemImage: section.icon)
                                .badge(badge(for: section))
                                .tag(SidebarSelection.section(section))
                        }
                    }
                }
            } else {
                ForEach(results, content: searchResultRow)
                if results.isEmpty {
                    Text("No matching settings").foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $navigation.searchText, placement: .sidebar, prompt: Text("Search settings"))
        .searchFocused($isSearchFocused)
        .onSubmit(of: .search) {
            activateSelectedResult(in: results)
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { press in
            handleSearchKeyPress(press, results: results)
        }
        .onChange(of: navigation.searchText) { _, newValue in
            syncSearchSelection(for: newValue)
        }
        .onAppear { isSearchFocused = true }
    }

    private func selectionBinding(
        isSearching: Bool,
        results: [SettingsSearchEntry]
    ) -> Binding<SidebarSelection?> {
        Binding(
            get: {
                if !isSearching {
                    .section(navigation.section)
                } else {
                    resolvedSelectedResult(in: results).map { .searchResult($0.id) }
                }
            },
            set: { selection in
                switch selection {
                case let .section(section):
                    navigation.section = section
                case let .searchResult(id):
                    selectedResultID = id
                case nil:
                    if isSearching {
                        selectedResultID = nil
                    }
                }
            }
        )
    }

    private func searchResultRow(_ result: SettingsSearchEntry) -> some View {
        Button {
            navigation.request(result.route)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(result.title).foregroundStyle(.primary)
                Text(result.context).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tag(SidebarSelection.searchResult(result.id))
    }

    private func syncSearchSelection(for query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            selectedResultID = nil
            return
        }
        let updatedResults = SettingsSearchIndex.results(for: query)
        if selectedResultID == nil || !updatedResults.contains(where: { $0.id == selectedResultID }) {
            selectedResultID = updatedResults.first?.id
        }
    }

    private func resolvedSelectedResult(in results: [SettingsSearchEntry]) -> SettingsSearchEntry? {
        if let selectedResultID, let selected = results.first(where: { $0.id == selectedResultID }) {
            return selected
        }
        return results.first
    }

    private func activateSelectedResult(in results: [SettingsSearchEntry]) {
        guard let selected = resolvedSelectedResult(in: results) else { return }
        navigation.request(selected.route)
    }

    private func handleSearchKeyPress(_ press: KeyPress, results: [SettingsSearchEntry]) -> KeyPress.Result {
        guard !results.isEmpty,
              press.modifiers.isDisjoint(with: [.command, .option, .control, .shift])
        else { return .ignored }
        switch press.key {
        case .upArrow:
            moveSearchSelection(by: -1, in: results)
            return .handled
        case .downArrow:
            moveSearchSelection(by: 1, in: results)
            return .handled
        case .return:
            guard !isSearchFocused else { return .ignored }
            activateSelectedResult(in: results)
            return .handled
        default:
            return .ignored
        }
    }

    private func moveSearchSelection(by delta: Int, in results: [SettingsSearchEntry]) {
        guard let current = resolvedSelectedResult(in: results),
              let index = results.firstIndex(where: { $0.id == current.id })
        else { return }
        let nextIndex = min(max(index + delta, 0), results.count - 1)
        selectedResultID = results[nextIndex].id
    }

    private func badge(for section: SettingsSection) -> Text? {
        guard section == .diagnostics, diagnosticsIssueCount > 0 else { return nil }
        return Text(diagnosticsIssueCount.formatted())
    }
}
