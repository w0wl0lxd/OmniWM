// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SettingsSearchIndex {
    // Ranks title prefix first, then title match, then keyword or context match. Order is stable inside a rank.
    static func results(for query: String) -> [SettingsSearchEntry] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let phrase = words.joined(separator: " ")
        var ranked: [(rank: Int, offset: Int)] = []
        for (offset, entry) in entries.enumerated() {
            if let rank = rank(of: entry, words: words, phrase: phrase) { ranked.append((rank, offset)) }
        }
        ranked.sort { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
        return ranked.map { entries[$0.offset] }
    }

    private static let matchOptions: String.CompareOptions = [
        .caseInsensitive,
        .diacriticInsensitive,
        .widthInsensitive
    ]

    private static func matches(_ text: String, _ needle: String) -> Bool {
        text.range(of: needle, options: matchOptions) != nil
    }

    private static func rank(of entry: SettingsSearchEntry, words: [String], phrase: String) -> Int? {
        if entry.title.range(of: phrase, options: matchOptions.union(.anchored)) != nil { return 0 }
        if words.allSatisfy({ matches(entry.title, $0) }) { return 1 }
        let text = ([entry.title, entry.context] + entry.keywords).joined(separator: " ")
        return words.allSatisfy { matches(text, $0) } ? 2 : nil
    }

    static let styleSettings: [SettingsSearchEntry] = [
        setting("Custom Bar", section: .styles, tab: "lanes"),
        setting("Bar Widgets", section: .styles, tab: "lanes"),
        setting("Position", section: .styles, tab: "placement"),
        setting("Notch Mode", section: .styles, tab: "placement"),
        setting("Bar Thickness", section: .styles, tab: "appearance"),
        setting("Background Opacity", section: .styles, tab: "appearance"),
        setting("Notification Badges", section: .styles, tab: "behavior"),
        setting("Auto-Hide", section: .styles, tab: "behavior"),
        setting("Excluded Apps", section: .styles, tab: "apps"),
        setting("Icon Overrides", section: .styles, tab: "apps"),
        setting("Show Dynamic Island", section: .styles, tab: "island", anchor: "placement"),
        setting("Island Widgets", section: .styles, tab: "island"),
        setting("Component Regions", section: .styles, tab: "island"),
        setting("Island Appearance", section: .styles, tab: "island", anchor: "appearance"),
        setting("Island Interaction", section: .styles, tab: "island", anchor: "interaction"),
        setting("Island Motion", section: .styles, tab: "island", anchor: "interaction"),
        setting("Style Profile", section: .styles),
        setting("Color Palette", section: .styles),
        setting("Wallpaper Colors", section: .styles),
        setting("Clock", section: .styles, itemID: "clock"),
        setting("Weather", section: .styles, itemID: "weather"),
        setting("World Clock", section: .styles, itemID: "world-clock"),
        setting("Volume", section: .styles, itemID: "volume"),
        setting("Drawer", section: .styles, tab: "drawers")
    ]

    static let advancedSettings: [SettingsSearchEntry] = [
        setting("Settings File", section: .advanced, anchor: "Configuration Files"),
        setting("Shell Folder", section: .advanced, anchor: "Shell Development"),
        setting("IPC", section: .advanced, anchor: "Automation"),
        setting("Command-Line Tools", section: .advanced, anchor: "Command-Line Tools")
    ]

    static let networkSettings: [SettingsSearchEntry] = [
        setting("Widget Network Access", section: .network, anchor: NetworkPermissionsPage.widgetsAnchor),
        setting("Programs", section: .network, anchor: NetworkPermissionsPage.programsAnchor),
        setting("Built-in Services", section: .network, anchor: NetworkPermissionsPage.servicesAnchor),
        setting("Lyrics", section: .network, anchor: NetworkPermissionsPage.servicesAnchor)
    ]

    static func tabTitle(_ tab: String) -> String {
        switch tab {
        case "lanes": String(localized: "Bar Widgets")
        case "island": String(localized: "Dynamic Island")
        case "drawers": String(localized: "Drawers")
        case "placement": String(localized: "Placement")
        case "appearance": String(localized: "Appearance")
        case "behavior": String(localized: "Behavior")
        case "apps": String(localized: "Apps")
        case "status": String(localized: "macOS Status Item")
        case "statusMenu": String(localized: "Status Menu")
        case "hidden": String(localized: "Hidden Bar")
        default: tab.capitalized
        }
    }

    static func aliases(for section: SettingsSection) -> [String] {
        switch section {
        case .general: ["language", "startup", "login", "updates"]
        case .appearance: ["theme", "dark", "light", "animations", "corners", "borders", "glow"]
        case .styles: [
                "shell",
                "profile",
                "preset",
                "palette",
                "theme",
                "wallpaper",
                "custom bar",
                "workspace bar",
                "widgets",
                "widget",
                "clock",
                "calendar",
                "weather",
                "media",
                "volume",
                "drawer",
                "dynamic island",
                "focus ribbon",
                "components"
            ]
        case .menuBar: ["status bar", "hidden bar", "menu bar", "icons", "status menu", "controls"]
        case .network: [
                "permissions",
                "network",
                "internet",
                "privacy",
                "hosts",
                "servers",
                "consent",
                "trust",
                "providers",
                "programs",
                "weather",
                "lyrics",
                "organization",
                "mdm"
            ]
        case .layouts: ["spacing", "gaps", "margins", "niri", "dwindle", "columns", "tiling"]
        case .monitors: ["monitors", "displays", "screens", "routing"]
        case .appRules: ["app rules", "float", "tile", "bundle", "match"]
        case .windowSwitcher: ["alt-tab", "command-tab", "option-tab", "app switcher", "previews"]
        case .commandPalette: ["palette", "unified search", "top hits", "spotlight", "alfred"]
        case .hotkeys: ["hotkeys", "keyboard", "shortcuts", "hyper", "commands", "pause", "prefix", "mode key"]
        case .advanced: ["config", "toml", "luau", "ipc", "cli", "terminal"]
        default: [section.rawValue]
        }
    }
}
