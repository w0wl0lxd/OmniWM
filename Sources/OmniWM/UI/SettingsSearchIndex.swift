// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct SettingsSearchEntry: Identifiable {
    let title: String
    let route: SettingsRoute
    var keywords: [String] = []
    var id: String {
        "\(route.section.rawValue).\(route.tab ?? "").\(route.anchor ?? "").\(route.itemID ?? "").\(title)"
    }

    var context: String {
        [route.section.displayName, route.tab.map(SettingsSearchIndex.tabTitle)].compactMap { $0 }
            .joined(separator: " › ")
    }
}

enum SettingsSearchIndex {
    static let settings: [SettingsSearchEntry] = [
        setting("Saved Entries", section: .launcher),
        setting("App Folders", section: .launcher, anchor: "launcher-discovery"),
        setting("Extra CLI Folders", section: .launcher, anchor: "launcher-discovery"),
        setting("Custom Shell Executable", section: .launcher, anchor: "launcher-discovery"),
        setting("Execution Defaults", section: .launcher, anchor: "launcher-execution"),
        setting("Shell", section: .launcher, anchor: "launcher-execution"),
        setting("Terminal", section: .launcher, anchor: "launcher-execution"),
        setting("Enable Unified Search", section: .commandPalette),
        setting("Searched Modes", section: .commandPalette),
        setting("Clear Pick History", section: .commandPalette),
        setting("Language", section: .general, anchor: "Language"),
        setting("App Language", section: .general, anchor: "App Language"),
        setting("Startup", section: .general, anchor: "Startup"),
        setting("Start at Login", section: .general, anchor: "Start at Login"),
        setting("Open Login Items Settings...", section: .general, anchor: "Open Login Items Settings..."),
        setting("Windows", section: .general, anchor: "Windows"),
        setting("Tile All Standard Windows", section: .general, anchor: "Tile All Standard Windows"),
        setting("Updates", section: .general, anchor: "Updates"),
        setting("Check for Updates Automatically", section: .general, anchor: "Check for Updates Automatically"),
        setting("Check for Updates...", section: .general, anchor: "Check for Updates..."),
        setting("Appearance", section: .appearance, tab: "app", anchor: "Appearance"),
        setting("Show app icons in tab rails", section: .appearance, tab: "app", anchor: "Show app icons in tab rails"),
        setting("Enable Animations", section: .appearance, tab: "app", anchor: "Enable Animations"),
        setting("Slide Workspace Switches", section: .appearance, tab: "app", anchor: "Slide Workspace Switches"),
        setting("Animation Feel", section: .appearance, tab: "app", anchor: "Animation Feel"),
        setting("Tiling Animation Speed", section: .appearance, tab: "app", anchor: "Tiling Animation Speed"),
        setting("Window Borders", section: .appearance, tab: "borders", anchor: "Window Borders"),
        setting("Enable Borders", section: .appearance, tab: "borders", anchor: "Enable Borders"),
        setting("Border Width", section: .appearance, tab: "borders", anchor: "Border Width"),
        setting("Border Color", section: .appearance, tab: "borders", anchor: "Border Color"),
        setting("Gradient Border", section: .appearance, tab: "borders", anchor: "Gradient Border"),
        setting("Gradient Direction", section: .appearance, tab: "borders", anchor: "Gradient Direction"),
        setting("Gradient Start", section: .appearance, tab: "borders", anchor: "Gradient Start"),
        setting("Gradient End", section: .appearance, tab: "borders", anchor: "Gradient End"),
        setting("Glow", section: .appearance, tab: "borders", anchor: "Glow"),
        setting("Glow Radius", section: .appearance, tab: "borders", anchor: "Glow Radius"),
        setting("Glow Opacity", section: .appearance, tab: "borders", anchor: "Glow Opacity"),
        setting("Status Bar", section: .menuBar, tab: "status", anchor: "Status Bar"),
        setting("Show Workspace", section: .menuBar, tab: "status", anchor: "Show Workspace"),
        setting("Show OmniWM in Menu Bar", section: .menuBar, tab: "status", anchor: "Show OmniWM in Menu Bar"),
        setting("Menu Bar Background", section: .menuBar, tab: "status", anchor: "Menu Bar Background"),
        setting("Show Focused App Item", section: .menuBar, tab: "status", anchor: "Show Focused App Item"),
        setting("Show Layout", section: .menuBar, tab: "status", anchor: "Show Layout"),
        setting("Use Workspace Number", section: .menuBar, tab: "status", anchor: "Use Workspace Number"),
        setting("Show Focused App", section: .menuBar, tab: "status", anchor: "Show Focused App"),
        setting("Show Menu Bar Icon", section: .menuBar, tab: "status", anchor: "Show Menu Bar Icon"),
        setting("Hidden Bar", section: .menuBar, tab: "hidden", anchor: "Hidden Bar"),
        setting("Reset to Style Defaults", section: .menuBar, tab: "hidden", anchor: "Hidden Bar"),
        setting("Enable Hidden Bar", section: .menuBar, tab: "hidden", anchor: "Enable Hidden Bar"),
        setting(
            "Open Full Disk Access Settings",
            section: .menuBar,
            tab: "hidden",
            anchor: "Open Full Disk Access Settings"
        ),
        setting("Apps to Hide", section: .menuBar, tab: "hidden", anchor: "Apps to Hide"),
        setting("Hidden Icons Bar", section: .menuBar, tab: "hidden", anchor: "Hidden Icons Bar"),
        setting("Rehide Delay", section: .menuBar, tab: "hidden", anchor: "Rehide Delay"),
        setting("Status Menu", section: .menuBar, tab: "statusMenu", anchor: "Show Controls"),
        setting("Show Controls", section: .menuBar, tab: "statusMenu", anchor: "Show Controls"),
        setting("Show Control Help", section: .menuBar, tab: "statusMenu", anchor: "Show Control Help"),
        setting("Show OmniWM Items", section: .menuBar, tab: "statusMenu", anchor: "Show OmniWM Items"),
        setting("Controls Grid", section: .menuBar, tab: "statusMenu", anchor: "Show Controls"),
        setting("Status Menu Items", section: .menuBar, tab: "statusMenu", anchor: "Show OmniWM Items"),
        setting(
            "Default Layout",
            section: .workspaces,
            anchor: "Default Layout",
            keywords: ["general.defaultLayoutType", "defaultLayoutType"]
        ),
        setting("Layout Algorithm", section: .workspaces, anchor: "Layout Algorithm"),
        setting("Delete Workspace", section: .workspaces, anchor: "Delete Workspace"),
        setting("Display Name (optional)", section: .workspaces, anchor: "Display Name (optional)"),
        setting("Layout", section: .workspaces, anchor: "Layout"),
        setting("Home Monitor", section: .workspaces, anchor: "Home Monitor"),
        setting("macOS Arrangement", section: .monitors, anchor: "macOS Arrangement"),
        setting("OmniWM Routing Arrangement", section: .monitors, anchor: "OmniWM Routing Arrangement"),
        setting("Arrangement", section: .monitors, anchor: "Arrangement"),
        setting(
            "Reset Custom Arrangement to macOS Layout",
            section: .monitors,
            anchor: "Reset Custom Arrangement to macOS Layout"
        ),
        setting("Cross-Monitor Behavior", section: .monitors, tab: "behavior", anchor: "Cross-Monitor Behavior"),
        setting(
            "Focus Across Monitor at Edge",
            section: .monitors,
            tab: "behavior",
            anchor: "Focus Across Monitor at Edge"
        ),
        setting(
            "Move Window Across Monitor at Edge",
            section: .monitors,
            tab: "behavior",
            anchor: "Move Window Across Monitor at Edge"
        ),
        setting("Follow Window to Monitor", section: .monitors, tab: "behavior", anchor: "Follow Window to Monitor"),
        setting(
            "Constrain Cursor to Arrangement",
            section: .monitors,
            tab: "behavior",
            anchor: "Constrain Cursor to Arrangement"
        ),
        setting("Monitor Orientation", section: .monitors, tab: "behavior", anchor: "Monitor Orientation"),
        setting("Orientation Override", section: .monitors, tab: "behavior", anchor: "Orientation Override"),
        setting("Reset to Auto", section: .monitors, tab: "behavior", anchor: "Reset to Auto"),
        setting("Overview", section: .overview, anchor: "Overview"),
        setting("Enable Overview", section: .overview, anchor: "Enable Overview"),
        setting("Layout", section: .overview, anchor: "Layout"),
        setting("Zoom", section: .overview, anchor: "Zoom"),
        setting("Input", section: .overview, anchor: "Input"),
        setting("Invert Scrolling Direction", section: .overview, anchor: "Invert Scrolling Direction"),
        setting("Mouse Wheel Speed", section: .overview, anchor: "Mouse Wheel Speed"),
        setting("Toggle Overview Mouse Button", section: .overview, anchor: "Toggle Overview Mouse Button"),
        setting("Appearance", section: .overview, anchor: "Appearance"),
        setting(
            "Selected Border Matches Focus Border",
            section: .overview,
            anchor: "Selected Border Matches Focus Border"
        ),
        setting("macOS Gestures", section: .mouseTrackpad, tab: "trackpad", anchor: "macOS Gestures"),
        setting("Open Trackpad Settings", section: .mouseTrackpad, tab: "trackpad", anchor: "Open Trackpad Settings"),
        setting("Mouse Move & Resize", section: .mouseTrackpad, tab: "mouse", anchor: "Mouse Move & Resize"),
        setting(
            "Dwindle Group Across Displays",
            section: .mouseTrackpad,
            tab: "mouse",
            anchor: "Dwindle Group Across Displays"
        ),
        setting("Drag edge scroll delay", section: .mouseTrackpad, tab: "mouse", anchor: "Drag edge scroll delay"),
        setting(
            "Fixed drag edge zone width",
            section: .mouseTrackpad,
            tab: "mouse",
            anchor: "Fixed drag edge zone width"
        ),
        setting("Wheel: switch workspace", section: .mouseTrackpad, tab: "mouse", anchor: "Wheel: switch workspace"),
        setting(
            "Wheel: move column to workspace",
            section: .mouseTrackpad,
            tab: "mouse",
            anchor: "Wheel: move column to workspace"
        ),
        setting("Wheel: focus column", section: .mouseTrackpad, tab: "mouse", anchor: "Wheel: focus column"),
        setting(
            "Wheel: move column left or right",
            section: .mouseTrackpad,
            tab: "mouse",
            anchor: "Wheel: move column left or right"
        ),
        setting("Invert wheel direction", section: .mouseTrackpad, tab: "mouse", anchor: "Invert wheel direction"),
        setting("Wheel action cooldown", section: .mouseTrackpad, tab: "mouse", anchor: "Wheel action cooldown"),
        setting("Focus Follows Mouse", section: .mouseTrackpad, tab: "mouse", anchor: "Focus Follows Mouse"),
        setting(
            "Enable Focus Follows Mouse",
            section: .mouseTrackpad,
            tab: "mouse",
            anchor: "Enable Focus Follows Mouse"
        ),
        setting(
            "Raise Window When Focus Follows Mouse",
            section: .mouseTrackpad,
            tab: "mouse",
            anchor: "Raise Window When Focus Follows Mouse"
        ),
        setting("Focus Lock Modifier", section: .mouseTrackpad, tab: "mouse", anchor: "Focus Lock Modifier"),
        setting(
            "Only Focus Fully Visible Niri Windows", section: .mouseTrackpad, tab: "mouse",
            anchor: "Only Focus Fully Visible Niri Windows"
        ),
        setting("Edge navigation interval", section: .mouseTrackpad, tab: "mouse", anchor: "Edge navigation interval"),
        setting("Quake Terminal", section: .quakeTerminal, anchor: "Quake Terminal"),
        setting("Enable Quake Terminal", section: .quakeTerminal, anchor: "Enable Quake Terminal"),
        setting("Terminal", section: .quakeTerminal, anchor: "Terminal"),
        setting("Kitty Placement", section: .quakeTerminal, anchor: "Kitty Placement"),
        setting("Override Kitty Placement", section: .quakeTerminal, anchor: "Override Kitty Placement"),
        setting("Kitty Behavior", section: .quakeTerminal, anchor: "Kitty Behavior"),
        setting("Kitty Appearance", section: .quakeTerminal, anchor: "Kitty Appearance"),
        setting("Override Kitty Opacity", section: .quakeTerminal, anchor: "Override Kitty Opacity"),
        setting("foot Placement", section: .quakeTerminal, anchor: "foot Placement"),
        setting("Override foot Placement", section: .quakeTerminal, anchor: "Override foot Placement"),
        setting("foot Behavior", section: .quakeTerminal, anchor: "foot Behavior"),
        setting("foot Appearance", section: .quakeTerminal, anchor: "foot Appearance"),
        setting("Override foot Opacity", section: .quakeTerminal, anchor: "Override foot Opacity"),
        setting("Dim Screen", section: .quakeTerminal, anchor: "Dim Screen"),
        setting("Position & Size", section: .quakeTerminal, anchor: "Position & Size"),
        setting("Position", section: .quakeTerminal, anchor: "Position"),
        setting("Show On", section: .quakeTerminal, anchor: "Show On"),
        setting("Width", section: .quakeTerminal, anchor: "Width"),
        setting("Height", section: .quakeTerminal, anchor: "Height"),
        setting("Reset to Default Position", section: .quakeTerminal, anchor: "Reset to Default Position"),
        setting("Appearance", section: .quakeTerminal, anchor: "Appearance"),
        setting("Background Effect", section: .quakeTerminal, anchor: "Background Effect"),
        setting("Quake Background Opacity", section: .quakeTerminal, anchor: "Quake Background Opacity"),
        setting("Background Blur", section: .quakeTerminal, anchor: "Background Blur"),
        setting("Behavior", section: .quakeTerminal, anchor: "Behavior"),
        setting("Animation Duration", section: .quakeTerminal, anchor: "Animation Duration"),
        setting("Auto-hide on Focus Loss", section: .quakeTerminal, anchor: "Auto-hide on Focus Loss"),
        setting("Ghostty Theme", section: .appTheming),
        setting("kitty Theme", section: .appTheming),
        setting("herdr Theme", section: .appTheming),
        setting("Neovim Theme", section: .appTheming),
        setting("Terminal Colors", section: .appTheming),
        setting("Add Custom Template…", section: .appTheming),
        setting("Template Placeholders", section: .appTheming),
        setting("Controls", section: .hotkeys, anchor: "Controls"),
        setting("System Hyper Trigger", section: .hotkeys, anchor: "System Hyper Trigger"),
        setting("Request Permission", section: .hotkeys, anchor: "Request Permission"),
        setting(
            "Pause Palette Paste During Secure Input",
            section: .hotkeys,
            anchor: "Pause Palette Paste During Secure Input"
        ),
        setting("Reset to Defaults", section: .hotkeys, anchor: "Reset to Defaults"),
        setting("Shortcuts", section: .hotkeys, anchor: "Shortcuts"),
        setting("Command, shortcut, or scope", section: .hotkeys, anchor: "Command, shortcut, or scope"),
        setting("Reset Hotkeys", section: .hotkeys, anchor: "Reset Hotkeys"),
        setting("Private-API Capability", section: .diagnostics, anchor: "Private-API Capability"),
        setting("Run Private-API Probe", section: .diagnostics, anchor: "Run Private-API Probe"),
        setting("Record a Problem", section: .diagnostics, anchor: "Record a Problem"),
        setting("Start Recording", section: .diagnostics, anchor: "Start Recording"),
        setting("Stop & Save Recording", section: .diagnostics, anchor: "Stop & Save Recording"),
        setting("Measure Performance", section: .diagnostics, anchor: "Measure Performance"),
        setting("Start Performance Capture", section: .diagnostics, anchor: "Start Performance Capture"),
        setting("Stop & Save Performance Capture", section: .diagnostics, anchor: "Stop & Save Performance Capture")
    ]
}

extension SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = SettingsSection.allCases.map { section in
        SettingsSearchEntry(
            title: section.displayName,
            route: SettingsRoute(section: section),
            keywords: aliases(for: section)
        )
    } + settings + layoutSettings + styleSettings + advancedSettings + networkSettings

    static func setting(
        _ title: LocalizedStringResource,
        section: SettingsSection,
        tab: String? = nil,
        anchor: String? = nil,
        itemID: String? = nil,
        keywords: [String] = []
    ) -> SettingsSearchEntry {
        SettingsSearchEntry(
            title: String(localized: title),
            route: SettingsRoute(section: section, tab: tab, anchor: anchor, itemID: itemID),
            keywords: keywords
        )
    }
}
