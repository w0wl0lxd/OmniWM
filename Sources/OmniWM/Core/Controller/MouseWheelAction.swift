// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

// A modifier plus a mouse-wheel tick that runs a workspace command, like the niri
// `Mod+WheelScrollDown cooldown-ms=150` binds. The wheel still scrolls Niri columns
// under the scroll modifier, and still reaches apps when no modifier matches.
enum MouseWheelAction: Equatable {
    case focusWorkspace(next: Bool)
    case moveColumnToWorkspace(next: Bool)

    private static let axisEpsilon: CGFloat = 0.001

    var command: HotkeyCommand {
        switch self {
        case let .focusWorkspace(next):
            .workspace(next ? .next : .previous)
        case let .moveColumnToWorkspace(next):
            .column(next ? .moveToWorkspaceDown : .moveToWorkspaceUp)
        }
    }

    // A wheel turned toward the user (negative deltaY) means "down", like niri WheelScrollDown.
    // An empty modifier set means the action is off. The scroll modifier keeps priority.
    nonisolated static func resolve(
        modifiers: CGEventFlags,
        deltaY: CGFloat,
        workspaceModifier: CGEventFlags,
        columnModifier: CGEventFlags,
        scrollModifier: CGEventFlags?
    ) -> MouseWheelAction? {
        guard abs(deltaY) > axisEpsilon else { return nil }
        if let scrollModifier, MouseEventHandler.modifierFlagsMatch(modifiers, required: scrollModifier) {
            return nil
        }
        let next = deltaY < 0
        if !workspaceModifier.isEmpty,
           MouseEventHandler.modifierFlagsMatch(modifiers, required: workspaceModifier)
        {
            return .focusWorkspace(next: next)
        }
        if !columnModifier.isEmpty,
           MouseEventHandler.modifierFlagsMatch(modifiers, required: columnModifier)
        {
            return .moveColumnToWorkspace(next: next)
        }
        return nil
    }
}

// Lets one wheel tick through, then drops the rest until the cooldown has passed.
struct MouseWheelActionGate: Equatable {
    private(set) var lastAdmittedAt: TimeInterval?

    mutating func admit(at now: TimeInterval, cooldown: TimeInterval) -> Bool {
        if let lastAdmittedAt, now - lastAdmittedAt < cooldown, now >= lastAdmittedAt {
            return false
        }
        lastAdmittedAt = now
        return true
    }
}

extension MouseEventHandler {
    // macOS turns a vertical wheel tick into a horizontal one while Shift is held.
    nonisolated static func wheelActionDelta(deltaX: CGFloat, deltaY: CGFloat, modifiers: CGEventFlags) -> CGFloat {
        if abs(deltaY) > 0.001 { return deltaY }
        return modifiers.contains(.maskShift) ? deltaX : 0
    }

    func wheelActionModifierFlags() -> [CGEventFlags] {
        guard let gestures = controller?.settings.gestures else { return [] }
        return [gestures.wheelWorkspaceModifier, gestures.wheelMoveColumnModifier]
            .map(\.cgEventFlags)
            .filter { !$0.isEmpty }
    }

    func resolvedWheelAction(modifiers: CGEventFlags, deltaY: CGFloat) -> MouseWheelAction? {
        guard let gestures = controller?.settings.gestures else { return nil }
        return MouseWheelAction.resolve(
            modifiers: modifiers,
            deltaY: deltaY,
            workspaceModifier: gestures.wheelWorkspaceModifier.cgEventFlags,
            columnModifier: gestures.wheelMoveColumnModifier.cgEventFlags,
            scrollModifier: gestures.scrollEnabled ? gestures.scrollModifierKey.cgEventFlag : nil
        )
    }

    func performWheelAction(_ action: MouseWheelAction, controller: WMController, at location: CGPoint) {
        guard controller.isEnabled, !controller.isOverviewOpen() else { return }
        if shouldBlockOwnWindowGestureInput(at: location) { return }
        guard !state.isResizing, !state.isMoving, !isLiveColumnDragActive else { return }
        let cooldown = TimeInterval(controller.settings.gestures.wheelActionCooldownMs) / 1_000
        guard wheelActionGate.admit(at: wheelActionClock(), cooldown: cooldown) else { return }
        controller.noteUserAction()
        _ = controller.commandHandler.performCommand(action.command)
    }
}
