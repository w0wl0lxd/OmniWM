// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

enum CLICompletionSelector {
    private typealias Catalog = CLICompletionCatalog

    private struct Context {
        var positionals: [String] = []
        var flags: Set<String> = []
        var valueFlag: String?
        var tiled = false

        var family: String {
            positionals.first ?? ""
        }

        var action: String {
            positionals.dropFirst().first ?? ""
        }

        init?(_ words: ArraySlice<String>) {
            for token in words {
                if let valueFlag {
                    if valueFlag == "--layout" { tiled = token == "tile" }
                    self.valueFlag = nil
                } else if token == "--" || token == "--exec" {
                    return nil
                } else if token.hasPrefix("--") {
                    flags.insert(token)
                    if Catalog.valueFlags.contains(token), !(family == "query" && token == "--scratchpad") {
                        valueFlag = token
                    }
                } else {
                    positionals.append(token)
                }
            }
            if CLINormalizedArguments.isShellPayload(positionals) { return nil }
        }

        func values(for flag: String) -> [String] {
            if flag == "--format", family == "subscribe" {
                return CLIOutputFormat.allCases.filter(\.prefersJSON).map(\.rawValue)
            }
            if flag == "--sort", family != "query" || action != "windows" { return [] }
            let values = Catalog.flagValuesByName[flag] ?? []
            if flag == "--layout", flags.contains("--scratchpad") { return values.filter { $0 != "tile" } }
            return values
        }

        var ruleFlags: [String] {
            if positionals.count == 1 { return Catalog.ruleActionNames }
            if action == "apply" {
                let targets = Catalog.ruleApplyFlags
                return flags.isDisjoint(with: targets) ? targets : []
            }
            guard action == "add" || (action == "replace" && positionals.count >= 3) else { return [] }
            let workspaceFlags = ["--assign-to-workspace", "--assign-to-workspace-for-all-windows"]
            if flags.contains("--scratchpad") {
                return Catalog.ruleDefinitionFlags.filter { !workspaceFlags.contains($0) }
            }
            if tiled || !flags.isDisjoint(with: workspaceFlags) {
                return Catalog.ruleDefinitionFlags.filter { $0 != "--scratchpad" }
            }
            return Catalog.ruleDefinitionFlags
        }
    }

    static func suggestions(words: [String], filterPrefix: Bool = true) -> [String] {
        guard words.count > 1, let prefix = words.last,
              let context = Context(words.dropFirst().dropLast()) else { return [] }
        if context.valueFlag == "--fields", context.family == "query" {
            return commaSuggestions(Catalog.queryFieldsByName[context.action] ?? [], prefix: prefix)
        }
        var choices: [String]
        if let flag = context.valueFlag {
            choices = context.values(for: flag)
        } else {
            choices = candidates(context)
            if ["subscribe", "watch"].contains(context.family), prefix.contains(",") {
                return commaSuggestions(choices, prefix: prefix)
            }
            if prefix.hasPrefix("--") { choices += ["--format", "--json"] }
        }
        return Set(choices.filter { !context.flags.contains($0) && (!filterPrefix || $0.hasPrefix(prefix)) }).sorted()
    }

    private static func candidates(_ context: Context) -> [String] {
        let positionals = context.positionals
        guard let family = positionals.first else { return Catalog.topLevelCommands }
        let action = context.action
        switch family {
        case "completion":
            return positionals.count == 1 ? CLIShell.allCases.map(\.rawValue) : []
        case "query":
            return positionals.count == 1 ? Catalog.queryNames : Catalog.queryFlagsByName[action] ?? []
        case "command":
            return commandCandidates(positionals: positionals, action: action)
        case "rule": return context.ruleFlags
        case "capture":
            if positionals.count == 1 { return Catalog.captureActionNames }
            return positionals.count == 2 && action == "start" ? Catalog.captureProfiles : []
        case "workspace":
            return workspaceCandidates(positionals: positionals, action: action)
        case "window":
            return windowCandidates(positionals: positionals, action: action)
        case "dwindle":
            return positionals.count == 1 ? Catalog.dwindleActionNames : []
        case "shell":
            if positionals.count == 1 { return Catalog.shellActionNames }
            return action == "render" ? [Catalog.shellRenderPopoutFlag] : []
        case "subscribe",
             "watch":
            if positionals.count > 1 || context.flags.contains("--all") {
                return family == "watch" ? Catalog.watchFlags : Catalog.subscribeFlags
            }
            return family == "watch" ? Catalog.watchTokens : Catalog.subscribeTokens
        default:
            return []
        }
    }

    private static func commandCandidates(positionals: [String], action: String) -> [String] {
        let path = positionals.dropFirst().prefix(2).joined(separator: " ")
        switch positionals.count {
        case 1: return Catalog.commandFirstWords
        case 2: return Catalog.commandSlotThreeSuggestionsByFirst[action] ?? []
        case 3:
            return Catalog.commandSlotFourSuggestionsByPath[path]
                ?? Catalog.commandSlotFourFallbackByFirst[action] ?? []
        case 4: return Catalog.commandSlotFiveSuggestionsByPath[path] ?? []
        default: return []
        }
    }

    private static func workspaceCandidates(positionals: [String], action: String) -> [String] {
        if positionals.count == 1 { return Catalog.workspaceActionNames }
        guard action == Catalog.workspaceMoveActionName, positionals.count <= 4 else { return [] }
        let directions = positionals.count == 3 ? Catalog.workspaceMoveDirections : []
        return directions + Catalog.workspaceMoveOptionalFlags
    }

    private static func windowCandidates(positionals: [String], action: String) -> [String] {
        if positionals.count == 1 { return Catalog.windowActionNames }
        if action == "gather" { return [Catalog.windowGatherReachFlag] }
        guard action == "mark" else { return [] }
        if positionals.count == 2 { return Catalog.windowMarkActionNames }
        return positionals.count == 3 && positionals.last == "list" ? Catalog.windowMarkListFlags : []
    }

    private static func commaSuggestions(_ choices: [String], prefix: String) -> [String] {
        let parts = prefix.split(separator: ",", omittingEmptySubsequences: false)
        let selected = Set(parts.dropLast().map(String.init))
        guard selected.isSubset(of: choices.filter { !$0.hasPrefix("--") }) else { return [] }
        let partial = parts.last ?? ""
        let leading = String(prefix.dropLast(partial.count))
        return Set(choices.compactMap { choice in
            guard !choice.hasPrefix("--"), !selected.contains(choice), choice.hasPrefix(partial) else {
                return nil
            }
            return leading + choice
        }).sorted()
    }
}
