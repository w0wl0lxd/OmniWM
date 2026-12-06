// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
import OmniWMIPC

extension IPCMonitorFocusCommand {
    func actionDisplayName() -> LocalizedStringResource {
        switch self {
        case .previous: LocalizedStringResource(
                "command.monitor.previous", defaultValue: "Focus Previous Monitor in Order", table: "Commands",
                bundle: .omniWM
            )
        case .next: LocalizedStringResource(
                "command.monitor.next", defaultValue: "Focus Next Monitor in Order", table: "Commands", bundle: .omniWM
            )
        case .last: LocalizedStringResource(
                "command.monitor.last", defaultValue: "Focus Last Active Monitor", table: "Commands", bundle: .omniWM
            )
        case .left: LocalizedStringResource(
                "command.monitor.left", defaultValue: "Focus Monitor on Left", table: "Commands", bundle: .omniWM
            )
        case .right: LocalizedStringResource(
                "command.monitor.right", defaultValue: "Focus Monitor on Right", table: "Commands", bundle: .omniWM
            )
        case .up: LocalizedStringResource(
                "command.monitor.up", defaultValue: "Focus Monitor Above", table: "Commands", bundle: .omniWM
            )
        case .down: LocalizedStringResource(
                "command.monitor.down", defaultValue: "Focus Monitor Below", table: "Commands", bundle: .omniWM
            )
        }
    }

    func actionSpec() -> ActionSpec {
        let id: String
        let binding: KeyBinding
        switch self {
        case .previous:
            id = "focusMonitorPrevious"
            binding = .unassigned
        case .next:
            id = "focusMonitorNext"
            binding = KeyBinding(keyCode: UInt32(kVK_Tab), modifiers: UInt32(controlKey | cmdKey))
        case .last:
            id = "focusMonitorLast"
            binding = KeyBinding(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(controlKey | cmdKey))
        case .left:
            id = "focusMonitor.left"
            binding = .unassigned
        case .right:
            id = "focusMonitor.right"
            binding = .unassigned
        case .up:
            id = "focusMonitor.up"
            binding = .unassigned
        case .down:
            id = "focusMonitor.down"
            binding = .unassigned
        }
        return ActionCatalog.action(
            id: id,
            command: .monitorFocus(self),
            category: .monitor,
            binding: binding,
            keywords: isDirectional ? ["display", "screen", "geometric"] : []
        )
    }

    var isDirectional: Bool {
        switch self {
        case .left,
             .right,
             .up,
             .down: true
        case .previous,
             .next,
             .last: false
        }
    }
}
