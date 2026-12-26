// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Carbon
import Observation

@MainActor
enum CommandPaletteSearch {
    private struct WindowSearchMatch {
        let item: CommandPaletteWindowItem
        let rank: Int
        let recency: Int
    }

    private static let unassignedShortcut = "Unassigned"
    private static let noShortcut = "No shortcut"
    private static let hiddenSearchTerms = ActionCatalog.uniqueTerms([
        "hidden".lowercased(),
        "hidden"
    ])
    private static let commandCategoryOrder = Dictionary(
        uniqueKeysWithValues: HotkeyCategory.allCases.enumerated().map { ($0.element, $0.offset) }
    )

    static func filterWindowItems(
        _ items: [CommandPaletteWindowItem],
        query rawQuery: String
    ) -> [CommandPaletteWindowItem] {
        let parsed = PaletteWindowQuery(rawQuery)
        let query = parsed.text
        if query.isEmpty { return parsed.hasFilters ? items.filter { parsed.matches($0) } : items }

        var partialMatches: [CommandPaletteWindowItem] = []
        var markedMatches: [CommandPaletteWindowItem] = []
        var otherMatches: [WindowSearchMatch] = []
        for (recency, item) in items.enumerated() where parsed.matches(item) {
            if item.markNames.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
                markedMatches.append(item)
            } else if let rank = windowSearchRank(item, query: query) {
                otherMatches.append(.init(item: item, rank: rank, recency: recency))
            } else if parsed.matchesWords(in: item) {
                partialMatches.append(item)
            }
        }
        return markedMatches + otherMatches.sorted {
            $0.rank == $1.rank ? $0.recency < $1.recency : $0.rank < $1.rank
        }.map(\.item) + partialMatches
    }

    private static func windowSearchRank(_ item: CommandPaletteWindowItem, query: String) -> Int? {
        if let offset = matchOffset(in: item.title, query: query) {
            return offset
        }
        if let offset = matchOffset(in: item.appName, query: query) {
            return 1000 + offset
        }
        if let offset = item.workspaceNames.compactMap({ matchOffset(in: $0, query: query) }).min() {
            return 2000 + offset
        }
        if item.isAppHidden,
           let term = hiddenSearchTerms.first(where: { $0.contains(query) }),
           let range = term.range(of: query)
        {
            return 3000 + term.distance(from: term.startIndex, to: range.lowerBound)
        }
        return nil
    }

    static func filterMenuItems(_ items: [MenuItemModel], query rawQuery: String) -> [MenuItemModel] {
        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty {
            return items
        }
        let query = trimmedQuery.lowercased()

        let scored: [(MenuItemModel, Int)] = items.compactMap { item in
            if let pos = matchOffset(in: item.title, query: query) {
                return (item, pos)
            }

            if let pos = matchOffset(in: item.fullPath, query: query) {
                return (item, 1000 + pos)
            }

            return nil
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                if lhs.0.title.count != rhs.0.title.count { return lhs.0.title.count < rhs.0.title.count }
                return lhs.0.title < rhs.0.title
            }
            .map(\.0)
    }

    static func filterClipboardItems(
        _ items: [ClipboardPaletteItem],
        query rawQuery: String
    ) -> [ClipboardPaletteItem] {
        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty {
            return items
        }
        let query = trimmedQuery.lowercased()

        let scored: [(ClipboardPaletteItem, Int)] = items.compactMap { item in
            if let pos = matchOffset(in: item.title, query: query) {
                return (item, pos)
            }

            if let pos = matchOffset(in: item.searchText, query: query) {
                return (item, 1000 + pos)
            }

            if let pos = matchOffset(in: item.subtitle, query: query) {
                return (item, 2000 + pos)
            }

            if let pos = matchOffset(in: item.kind.rawValue, query: query) {
                return (item, 3000 + pos)
            }

            return nil
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.0.isPinned != rhs.0.isPinned { return lhs.0.isPinned }
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                if lhs.0.title.count != rhs.0.title.count { return lhs.0.title.count < rhs.0.title.count }
                return lhs.0.title < rhs.0.title
            }
            .map(\.0)
    }

    private static func matchOffset(in text: String, query: String) -> Int? {
        guard !text.isEmpty else { return nil }
        let lowered = text.lowercased()
        guard let range = lowered.range(of: query) else { return nil }
        return lowered.distance(from: lowered.startIndex, to: range.lowerBound)
    }

    static func filterCommandItems(
        _ items: [CommandPaletteCommandItem],
        query rawQuery: String
    ) -> [CommandPaletteCommandItem] {
        let query = ActionCatalog.normalizedSearchTerm(rawQuery)
        if query.isEmpty {
            return items.sorted(by: commandCatalogOrder)
        }

        var matches: [(index: Int, rank: Int)] = []
        for index in items.indices {
            if let rank = commandSearchRank(items[index], query: query) {
                matches.append((index, rank))
            }
        }
        matches.sort { lhs, rhs in
            lhs.rank == rhs.rank ? commandTitleOrder(items[lhs.index], items[rhs.index]) : lhs.rank < rhs.rank
        }
        return matches.map { items[$0.index] }
    }

    static func observeCommandItems(
        from wmController: WMController, update: @escaping @MainActor ([CommandPaletteCommandItem]) -> Void
    ) {
        update(buildCommandItems(from: wmController))
        wmController.configScript?.onCommandsChanged = { [weak wmController] in
            guard let wmController else { return }
            update(buildCommandItems(from: wmController))
        }
    }

    static func buildCommandItems(from wmController: WMController) -> [CommandPaletteCommandItem] {
        let layoutType = wmController.activeWorkspace().map {
            wmController.settings.workspaces.layoutType(for: $0.name)
        } ?? .niri
        let triggersByID = Dictionary(
            wmController.settings.hotkeyBindings.map { ($0.id, $0.binding) },
            uniquingKeysWith: { first, _ in first }
        )

        let apps = wmController.shellAppCatalog.definitions.values.filter { $0.id != ShellAppWindowManager.exampleID }
        let appSpecs = apps.flatMap { app in
            [false, true].compactMap { ActionCatalog.shellAppSpec(appID: app.id, title: app.title, newWindow: $0) }
        }
        var specs = ActionCatalog.allSpecs() + appSpecs
        for command in wmController.configScript?.acceptedCommands ?? [] {
            specs.append(command.paletteSpec)
        }
        return specs.filter {
            !$0.command.isPresentationLocal && wmController.settings.isCommandFeatureEnabled($0.command)
        }.map { spec in
            let trigger = spec.visibility == .unassignable ? nil : triggersByID[spec.id]
            let hasShortcut = trigger?.isUnassigned == false
            let shortcut = if spec.visibility == .unassignable {
                noShortcut
            } else if let trigger, hasShortcut {
                trigger.displayString
            } else {
                unassignedShortcut
            }
            let canonicalShortcut = if spec.visibility == .unassignable {
                "No shortcut"
            } else if hasShortcut {
                trigger?.humanReadableString ?? shortcut
            } else {
                "Unassigned"
            }
            return CommandPaletteCommandItem(
                spec: spec,
                shortcut: shortcut,
                hasShortcut: hasShortcut,
                shortcutSearchTerms: ActionCatalog.uniqueTerms([
                    shortcut,
                    canonicalShortcut
                ]).map(ActionCatalog.normalizedSearchTerm),
                isLayoutCompatible: CommandHandler.isLayoutCompatible(
                    spec.layoutCompatibility,
                    with: layoutType
                )
            )
        }
        .sorted(by: commandCatalogOrder)
    }
}

extension CommandPaletteSearch {
    private static func commandSearchRank(_ item: borrowing CommandPaletteCommandItem, query: String) -> Int? {
        let keys = ActionCatalog.searchKeys(for: item.spec)
        if keys.title.hasPrefix(query) { return 0 }
        if containsQuery(keys.title, query) { return 1 }
        for term in keys.terms where containsQuery(term, query) { return 2 }
        for term in keys.categoryTerms where containsQuery(term, query) { return 3 }
        for term in keys.layoutTerms where containsQuery(term, query) { return 4 }
        for term in item.shortcutSearchTerms where containsQuery(term, query) { return 5 }

        return matchesAbbreviation(keys.title, query) ? 6 : nil
    }

    private static func matchesAbbreviation(_ name: String, _ query: String) -> Bool {
        let title = name.utf8Span
        if title.isKnownASCII {
            let bytes = title.span
            let search = query.utf8Span
            let needle = search.span
            var matched = 0
            for index in bytes.indices where bytes[index] == needle[matched] {
                matched += 1
                if matched == needle.count { return true }
            }
        } else {
            var remaining = query[...]
            for character in name where character == remaining.first {
                remaining.removeFirst()
                if remaining.isEmpty { return true }
            }
        }
        return false
    }

    private static func containsQuery(_ term: String, _ query: String) -> Bool {
        let text = term.utf8Span
        guard text.isKnownASCII else { return term.contains(query) }
        let bytes = text.span
        let search = query.utf8Span
        let needle = search.span
        guard bytes.count >= needle.count else { return false }
        for start in 0 ... (bytes.count - needle.count) where bytes[start] == needle[0] {
            var matched = 1
            while matched < needle.count, bytes[start + matched] == needle[matched] { matched += 1 }
            if matched == needle.count { return true }
        }
        return false
    }

    private static func commandCatalogOrder(_ lhs: CommandPaletteCommandItem, _ rhs: CommandPaletteCommandItem)
        -> Bool
    {
        let leftCategory = commandCategoryOrder[lhs.spec.category] ?? .max
        let rightCategory = commandCategoryOrder[rhs.spec.category] ?? .max
        return leftCategory == rightCategory ? commandTitleOrder(lhs, rhs) : leftCategory < rightCategory
    }

    private static func commandTitleOrder(_ lhs: CommandPaletteCommandItem, _ rhs: CommandPaletteCommandItem)
        -> Bool
    {
        let titleOrder = lhs.spec.title.localizedStandardCompare(rhs.spec.title)
        return titleOrder == .orderedSame ? lhs.id < rhs.id : titleOrder == .orderedAscending
    }

    static func orderWindowItems(
        _ items: [CommandPaletteWindowItem],
        focusRecencyOrder: [WindowToken],
        confirmedFocusToken: WindowToken? = nil,
        focusedWindowToken: WindowToken? = nil
    ) -> [CommandPaletteWindowItem] {
        let focusOrder = [confirmedFocusToken, focusedWindowToken].compactMap { $0 } + focusRecencyOrder
        let focusRanks = Dictionary(
            focusOrder.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        return items.sorted {
            (
                $0.isAppHidden ? 1 : 0,
                focusRanks[$0.id] ?? Int.max,
                $0.appName,
                $0.title
            ) < (
                $1.isAppHidden ? 1 : 0,
                focusRanks[$1.id] ?? Int.max,
                $1.appName,
                $1.title
            )
        }
    }

    static func buildWindowItems(
        from wmController: WMController,
        focusedWindow: CommandPaletteFocusTarget? = nil
    ) -> [CommandPaletteWindowItem] {
        let entries = wmController.workspaceManager.allEntries()
        var items: [CommandPaletteWindowItem] = []
        items.reserveCapacity(entries.count)

        for entry in entries {
            guard let handle = wmController.workspaceManager.handle(for: entry.token) else { continue }

            let presentation = wmController.appInfoCache.presentation(
                for: entry, title: AXWindowService.titlePreferFast(windowId: UInt32(entry.windowId))
            )
            let workspaceName = wmController.workspaceManager.descriptor(for: entry.workspaceId)?.name ?? "?"

            items.append(CommandPaletteWindowItem(
                id: entry.token,
                handle: handle,
                title: presentation.title ?? "",
                appName: presentation.name ?? "Unknown",
                workspaceName: workspaceName,
                isAppHidden: wmController.workspaceManager.isAppHidden(pid: entry.pid),
                markNames: wmController.windowMarkRegistry.names(for: entry.token),
                bundleIdentifier: entry.target.hostedMetadata == nil
                    ? wmController.appInfoCache.bundleId(for: entry.pid)
                    : nil,
                hostedSymbol: entry.target.hostedMetadata?.icon,
                isMinimized: entry.observedState.isMinimized,
                isNativeFullscreen: entry.layoutReason == .nativeFullscreen,
                workspaceDisplayName: wmController.settings.workspaces.displayName(for: workspaceName)
            ))
        }

        return orderWindowItems(
            items,
            focusRecencyOrder: wmController.workspaceManager.windowFocusRecencyOrder,
            confirmedFocusToken: wmController.workspaceManager.selectedManagedToken,
            focusedWindowToken: focusedWindow?.windowToken
        )
    }
}

extension ConfigScriptNamedCommand {
    fileprivate var paletteSpec: ActionSpec {
        ActionSpec(
            id: "scriptCommand." + name, command: .configFunction(function), title: name,
            keywords: [], category: .script, visibility: .unassignable, layoutCompatibility: .shared,
            defaultBinding: .unassigned, ipcCommandName: nil
        )
    }
}
