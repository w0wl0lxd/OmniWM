// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

enum HotkeyCaptureResult {
    case applied
    case conflict(ConflictAlert)
    case rejected(String)
}

@MainActor enum HotkeyBindingEditor {
    static func triggerKeepingSide(
        _ newTrigger: HotkeyTrigger,
        for actionId: String,
        settings: SettingsStore
    ) -> HotkeyTrigger {
        guard let chord = newTrigger.chordBinding else { return newTrigger }
        let previousSide = settings.hotkeyBindings
            .first { $0.id == actionId }?.binding.chordBinding?.side ?? .either
        return .chord(chord.settingSide(previousSide))
    }

    static func trigger(for actionId: String, side: ModifierSide, settings: SettingsStore) -> HotkeyTrigger? {
        guard let chord = settings.hotkeyBindings.first(where: { $0.id == actionId })?.binding.chordBinding
        else { return nil }
        return .chord(chord.settingSide(side))
    }

    static func capture(
        _ newBinding: KeyBinding,
        for actionId: String,
        settings: SettingsStore
    ) -> HotkeyCaptureResult {
        capture(newBinding.isUnassigned ? .unassigned : .chord(newBinding), for: actionId, settings: settings)
    }

    static func capture(
        _ newTrigger: HotkeyTrigger,
        for actionId: String,
        settings: SettingsStore
    ) -> HotkeyCaptureResult {
        if let command = ActionCatalog.spec(for: actionId)?.command,
           command.isPresentationLocal,
           !PresentationShortcuts.isValidLocalTrigger(newTrigger, for: command)
        {
            return .rejected(
                "This shortcut is unavailable in the Command Palette and Overview. Choose another key combination."
            )
        }
        do {
            try settings.validateHotkeyTrigger(newTrigger)
        } catch {
            return .rejected(error.localizedDescription)
        }
        let conflicts = settings.findConflicts(for: newTrigger, excluding: actionId)
        guard conflicts.isEmpty else {
            return .conflict(
                ConflictAlert(
                    targetActionId: actionId,
                    newTrigger: newTrigger,
                    conflictingCommands: conflicts.map(\.command.displayName)
                )
            )
        }

        settings.updateTrigger(for: actionId, newTrigger: newTrigger)
        return .applied
    }

    static func captureModeKey(
        _ trigger: HotkeyTrigger,
        for actionId: String,
        settings: SettingsStore
    ) -> HotkeyCaptureResult {
        if ActionCatalog.spec(for: actionId)?.command.isPresentationLocal == true {
            return .rejected("Command Palette and Overview shortcuts cannot be used as mode keys.")
        }
        guard let key = trigger.chordBinding, KeyboardModeTable.isSupported(key) else {
            return .rejected(
                "A mode key is a single key, optionally with Shift. Escape always leaves the mode."
            )
        }
        if let other = settings.hotkeyBindings.first(where: { $0.id != actionId && $0.modeKey == key }) {
            return .rejected(
                "This key is already the mode key for \(other.command.displayName)."
            )
        }
        if settings.hotkeyBindings.contains(where: {
            !$0.command.isPresentationLocal && $0.binding.chordBinding?.conflicts(with: key) == true
        }) {
            return .rejected("A shortcut already uses this key")
        }
        settings.updateModeKey(for: actionId, newModeKey: key)
        return .applied
    }

    static func applyConflictResolution(_ alert: ConflictAlert, settings: SettingsStore) {
        let conflicts = settings.findConflicts(for: alert.newTrigger, excluding: alert.targetActionId)
        for conflict in conflicts {
            settings.clearBinding(for: conflict.id)
        }
        settings.updateTrigger(for: alert.targetActionId, newTrigger: alert.newTrigger)
    }
}

enum HotkeyInputMonitoringStatus: Equatable {
    case granted
    case denied

    init(granted: Bool) {
        self = granted ? .granted : .denied
    }

    var displayText: String {
        switch self {
        case .granted:
            "Granted"
        case .denied:
            "Denied"
        }
    }
}

enum HotkeySettingsDisplayModel {
    private static let defaultText = "Default"
    private static let unassignedText = "Unassigned"
    private static let normalizedUnassigned = ActionCatalog.normalizedSearchTerm(unassignedText)
    private static let normalizedDefault = ActionCatalog.normalizedSearchTerm(defaultText)

    enum Filter: String, CaseIterable {
        case all = "All"
        case assigned = "Assigned"
        case unassigned = "Unassigned"
        case modeKeys = "Mode Keys"
        case scripts = "Scripts"

        func includes(_ binding: HotkeyBinding) -> Bool {
            switch self {
            case .all: true
            case .assigned: !binding.binding.isUnassigned
            case .unassigned: binding.binding.isUnassigned
            case .modeKeys: binding.modeKey != nil
            case .scripts: false
            }
        }

        func includes(_ binding: ConfigScriptBinding) -> Bool {
            switch self {
            case .all,
                 .scripts: true
            case .assigned: !binding.chord.isUnassigned
            case .unassigned: binding.chord.isUnassigned
            case .modeKeys: binding.modeKey != nil || binding.mode != nil
            }
        }
    }

    struct Group: Identifiable {
        let category: HotkeyCategory
        let bindings: [HotkeyBinding]

        var id: HotkeyCategory {
            category
        }
    }

    static func search(
        _ query: String,
        bindings: [HotkeyBinding],
        presentationShortcuts: PresentationShortcuts? = nil,
        filter: Filter = .all
    ) -> [Group] {
        let normalizedQuery = ActionCatalog.normalizedSearchTerm(query)
        let chord = searchChord(query)
        var bindingsByCategory: [HotkeyCategory: [HotkeyBinding]] = [:]
        for binding in bindings where filter.includes(binding) {
            guard ActionCatalog.visibility(for: binding.id).map({ ![.unassignable, .niriSettings].contains($0) })
                ?? true,
                matchesSearch(
                    normalizedQuery,
                    chord: chord,
                    binding: binding,
                    presentationShortcuts: presentationShortcuts
                )
            else { continue }
            bindingsByCategory[binding.category, default: []].append(binding)
        }
        return HotkeyCategory.allCases.compactMap { category in
            bindingsByCategory[category].map { Group(category: category, bindings: $0) }
        }
    }

    static func search(
        _ query: String, scriptBindings: [ConfigScriptBinding], filter: Filter = .all
    ) -> [ConfigScriptBinding] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let chord = searchChord(term)
        return scriptBindings.filter { binding in
            guard filter.includes(binding) else { return false }
            if term.isEmpty { return true }
            if let chord, binding.chord == chord || binding.modeKey == chord { return true }
            return binding.rawChord.localizedCaseInsensitiveContains(term)
                || binding.modeKey?.humanReadableString.localizedCaseInsensitiveContains(term) == true
                || binding.modeName?.localizedCaseInsensitiveContains(term) == true
                || binding.label?.localizedCaseInsensitiveContains(term) == true
                || binding.commandText.localizedCaseInsensitiveContains(term)
                || binding.sourceLocation.localizedCaseInsensitiveContains(term)
        }
    }

    static func search(
        _ query: String, scriptCommands: [ConfigScriptNamedCommand], filter: Filter = .all
    ) -> [ConfigScriptNamedCommand] {
        guard filter == .all || filter == .scripts else { return [] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return scriptCommands }
        return scriptCommands.filter {
            $0.name.localizedCaseInsensitiveContains(term) || $0.sourceLocation.localizedCaseInsensitiveContains(term)
        }
    }

    private static func searchChord(_ query: String) -> KeyBinding? {
        guard query.contains("+") else { return nil }
        let parts = query.components(separatedBy: "+").map { component in
            let word = component.trimmingCharacters(in: .whitespacesAndNewlines)
            switch word.lowercased() {
            case "cmd": return "Command"
            case "ctrl": return "Control"
            case "alt",
                 "opt": return "Option"
            default: return word
            }
        }
        return KeySymbolMapper.fromHumanReadable(parts.joined(separator: "+"))
    }

    private static func matchesSearch(
        _ normalizedQuery: String,
        chord: KeyBinding?,
        binding: HotkeyBinding,
        presentationShortcuts: PresentationShortcuts?
    ) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        if let terms = ActionCatalog.normalizedSearchTerms(for: binding.id) {
            // Shared usage such as "command move <left|right|up|down>" describes
            // every variant. Only the command words identify this shortcut.
            if terms.contains(where: { term in
                guard term.hasPrefix("command "), let start = term.firstIndex(of: "<") else {
                    return term.contains(normalizedQuery)
                }
                return term[..<start].contains(normalizedQuery)
            }) { return true }
        } else if ActionCatalog.normalizedSearchTerm(binding.command.displayName).contains(normalizedQuery)
            || ActionCatalog.normalizedSearchTerm(binding.command.layoutCompatibility.rawValue)
            .contains(normalizedQuery)
        {
            return true
        }
        func matches(_ trigger: HotkeyTrigger) -> Bool {
            if let chord, trigger.chordBinding == chord { return true }
            return ActionCatalog.normalizedSearchTerm(displayString(for: trigger)).contains(normalizedQuery)
                || ActionCatalog.normalizedSearchTerm(humanReadableString(for: trigger)).contains(normalizedQuery)
        }

        if let modeKey = binding.modeKey, matches(.chord(modeKey)) { return true }
        switch binding.binding {
        case .unassigned:
            return normalizedUnassigned.contains(normalizedQuery)
        case .presentationDefault:
            if normalizedDefault.contains(normalizedQuery) { return true }
        case .chord,
             .mouseButton:
            return matches(binding.binding)
        }
        if let shortcut = ActionCatalog.spec(for: binding.command)?.defaultBinding, matches(.chord(shortcut)) {
            return true
        }
        return presentationShortcuts?.chords(for: binding.command).contains { matches(.chord($0)) } == true
    }

    static func displayString(for binding: KeyBinding) -> String {
        binding.isUnassigned ? unassignedText : binding.displayString
    }

    static func displayString(for trigger: HotkeyTrigger) -> String {
        switch trigger {
        case .presentationDefault:
            return defaultText
        case .unassigned:
            return unassignedText
        case let .chord(binding):
            return displayString(for: binding)
        case let .mouseButton(binding):
            return binding.displayString
        }
    }

    static func humanReadableString(for binding: KeyBinding) -> String {
        binding.isUnassigned ? unassignedText : binding.humanReadableString
    }

    static func humanReadableString(for trigger: HotkeyTrigger) -> String {
        switch trigger {
        case .presentationDefault:
            return defaultText
        case .unassigned:
            return unassignedText
        case let .chord(binding):
            return humanReadableString(for: binding)
        case let .mouseButton(binding):
            return binding.humanReadableString
        }
    }

    static func inputMonitoringStatus(
        preflightGranted: Bool,
        requestIfNeeded: Bool,
        requestGranted: Bool
    ) -> HotkeyInputMonitoringStatus {
        HotkeyInputMonitoringStatus(granted: preflightGranted || (requestIfNeeded && requestGranted))
    }
}

extension ConfigScriptBinding {
    var sourceLocation: String {
        "\(source):\(line)"
    }
}

extension ConfigScriptNamedCommand {
    var sourceLocation: String {
        "\(source):\(line)"
    }
}

struct ConflictAlert: Identifiable {
    let targetActionId: String
    let newTrigger: HotkeyTrigger
    let conflictingCommands: [String]

    var id: String {
        [
            targetActionId,
            newTrigger.humanReadableString,
            conflictingCommands.joined(separator: "|")
        ].joined(separator: ":")
    }

    var message: String {
        if conflictingCommands.count == 1 {
            return "This key combination is already used by \"\(conflictingCommands[0])\". Do you want to replace it?"
        }
        let commandList = conflictingCommands.joined(separator: ", ")
        return "This key combination is used by: \(commandList). Do you want to replace all?"
    }
}
