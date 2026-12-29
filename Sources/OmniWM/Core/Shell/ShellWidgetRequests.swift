// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

enum ShellPlacement: Sendable {
    case bar
    case island
}

struct ShellBarKey: Hashable, Sendable {
    let monitor: Monitor.ID
    var island = WorkspaceBarIslandSlice.all
    var placement = ShellPlacement.bar
}

struct ShellCommandOrigin {
    let monitor: Monitor.ID
    var anchor: ShellAnchor?
    var event = ShellEvent()
    var widget: String?
    var command: String?
    var island = false
    var isCurrent: (@MainActor @Sendable () -> Bool)?
    var report: (@MainActor @Sendable (String) -> Void)?
}

enum StatusItemClickMode: String, Sendable {
    case menu
    case native
}

enum ShellRequest: Equatable, Sendable {
    static let statusMenuCommand = "shell menu"
    static let hiddenBarPanelCommand = "hidden-bar panel"

    case command(IPCCommandRequest)
    case window(IPCWindowRequest)
    case statusMenu
    case menu(MenuContent)
    case moveFocusedWindow(target: String)
    case hiddenBarActivate(item: String)
    case statusItemActivate(target: String, mode: StatusItemClickMode, reanchor: Bool)

    init?(words: [String]) {
        if words == ["shell", "menu"] {
            self = .statusMenu
        } else if words == ["menu", "apple"] {
            self = .menu(.apple)
        } else if words == ["menu", "app"] {
            self = .menu(.application)
        } else if words.count == 3, words[0] == "hidden-bar", words[1] == "activate" {
            self = .hiddenBarActivate(item: words[2])
        } else if words.count >= 3, words.count <= 5, words[0] == "status-item", words[1] == "activate" {
            let mode: StatusItemClickMode
            if words.count >= 4 {
                guard let choice = StatusItemClickMode(rawValue: words[3]) else { return nil }
                mode = choice
            } else {
                mode = .menu
            }
            let reanchor = words.count >= 5 ? words[4] != "0" : true
            self = .statusItemActivate(target: words[2], mode: mode, reanchor: reanchor)
        } else if words.first == "window" {
            guard let request = IPCWindowRequest(actionWords: Array(words.dropFirst())) else { return nil }
            self = .window(request)
        } else {
            guard let request = IPCCommandRequest(commandWords: words) else { return nil }
            self = .command(request)
        }
    }
}

extension ShellRequest {
    var isHiddenBarActivation: Bool {
        if case .hiddenBarActivate = self { true } else { false }
    }

    var isHiddenBarPanel: Bool {
        self == .command(.init(.presentation(.hiddenBar)))
    }

    var opensCommandPalette: Bool {
        guard case let .command(request) = self else { return false }
        switch request.command {
        case .openCommandPalette,
             .openCommandPaletteMode: return true
        default: return false
        }
    }
}

enum ShellSettingsPane: String, Sendable {
    case battery
    case inputSource = "input-source"
    case wifi
    case bluetooth
    case brightness
    case notifications
    case focus
    case screenshot
    case appearance

    var url: URL? {
        if self == .screenshot {
            return URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")
        }
        let pane = switch self {
        case .battery: "com.apple.Battery-Settings.extension"
        case .inputSource: "com.apple.Keyboard-Settings.extension"
        case .wifi: "com.apple.wifi-settings-extension"
        case .bluetooth: "com.apple.BluetoothSettings"
        case .brightness: "com.apple.Displays-Settings.extension"
        case .notifications: "com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
        case .focus: "com.apple.Focus-Settings.extension"
        case .screenshot: ""
        case .appearance: "com.apple.Appearance-Settings.extension"
        }
        return URL(string: "x-apple.systempreferences:\(pane)")
    }
}

enum ShellAction: Equatable, Sendable {
    case wm(ShellRequest)
    case volume(ShellVolumeCommand)
    case microphone(ShellMicrophoneCommand)
    case brightness(ShellBrightnessCommand)
    case nightShift(ShellNightShiftCommand)
    case awake(ShellAwakeCommand)
    case media(ShellMediaCommand)
    case calendar(ShellCalendarCommand)
    case reminders(ShellRemindersCommand)
    case notifications(ShellNotificationsCommand)
    case inputSource(ShellInputSourceCommand)
    case wifi(ShellWiFiCommand)
    case bluetooth(ShellBluetoothCommand)
    case session(ShellSessionCommand)
    case appearance(ShellAppearanceCommand)
    case settings(ShellSettingsPane)
    case toggle(widget: String)
    case trigger(widget: String, name: String, value: String?)

    private static let domains: [String: @Sendable ([String]) -> ShellAction?] = [
        "volume": { ShellVolumeCommand(words: $0).map(ShellAction.volume) },
        "microphone": { ShellMicrophoneCommand(words: $0).map(ShellAction.microphone) },
        "brightness": { ShellBrightnessCommand(words: $0).map(ShellAction.brightness) },
        "night-shift": { ShellNightShiftCommand(words: $0).map(ShellAction.nightShift) },
        "media": { ShellMediaCommand(words: $0).map(ShellAction.media) },
        "calendar": { ShellCalendarCommand(words: $0).map(ShellAction.calendar) },
        "reminders": { ShellRemindersCommand(words: $0).map(ShellAction.reminders) },
        "notifications": { ShellNotificationsCommand(words: $0).map(ShellAction.notifications) },
        "input-source": { ShellInputSourceCommand(words: $0).map(ShellAction.inputSource) },
        "wifi": { ShellWiFiCommand(words: $0).map(ShellAction.wifi) },
        "bluetooth": { ShellBluetoothCommand(words: $0).map(ShellAction.bluetooth) },
        "appearance": { ShellAppearanceCommand(words: $0).map(ShellAction.appearance) },
        "session": {
            ShellAwakeCommand(words: $0).map(ShellAction.awake)
                ?? ShellSessionCommand(words: $0).map(ShellAction.session)
        }
    ]

    init?(_ text: String) {
        if text == ShellRequest.statusMenuCommand {
            self = .wm(.statusMenu)
            return
        }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count == 3, words[0] == "shell", words[1] == "toggle" {
            self = .toggle(widget: words[2])
        } else if words.count >= 4, words[0] == "shell", words[1] == "trigger" {
            let value = words.count > 4 ? words[4...].joined(separator: " ") : nil
            guard IPCShellRequest.trigger(widget: words[2], name: words[3], value: value).isValid else { return nil }
            self = .trigger(widget: words[2], name: words[3], value: value)
        } else if words.count == 2, words[1] == "settings", let pane = ShellSettingsPane(rawValue: words[0]) {
            self = .settings(pane)
        } else if let parse = words.first.flatMap({ Self.domains[$0] }) {
            guard let action = parse(Array(words.dropFirst())) else { return nil }
            self = action
        } else {
            guard let request = ShellRequest(words: words) else { return nil }
            self = .wm(request)
        }
    }
}

struct ShellMenuRequest {
    let monitor: Monitor.ID
    let target: String
    let anchor: ShellAnchor
    var label: CGRect?
    let view: NSView
}

struct ShellWidgetMenuRequest {
    let widget: String
    let monitor: Monitor.ID
    let anchor: ShellAnchor
    let view: NSView
}

struct ShellPreviewRequest {
    let monitor: Monitor.ID
    let target: String?
    let anchor: ShellAnchor?
}

enum ShellDragRequest {
    case began(monitor: Monitor.ID, target: String, at: CGPoint)
    case moved(CGPoint)
    case ended(CGPoint)
    case cancelled
}

struct ShellDropTarget: Equatable {
    let target: String
    let frame: CGRect
    let drop: Bool
    var inIsland = false
    var visible: CGRect?
}
