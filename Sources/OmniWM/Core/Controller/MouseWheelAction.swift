// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

// A modifier plus a mouse-wheel tick that runs a workspace or column command, like the niri
// `Mod+WheelScrollDown cooldown-ms=150` binds. A vertical tick switches workspace. A horizontal
// tick focuses or moves a column. The wheel still scrolls Niri columns under the scroll modifier,
// and still reaches apps when no modifier matches.
enum MouseWheelAction: Equatable {
    case focusWorkspace(next: Bool)
    case moveColumnToWorkspace(next: Bool)
    case focusColumn(next: Bool)
    case moveColumn(next: Bool)

    private static let axisEpsilon: CGFloat = 0.001

    var command: HotkeyCommand {
        switch self {
        case let .focusWorkspace(next):
            .workspace(next ? .next : .previous)
        case let .moveColumnToWorkspace(next):
            .column(next ? .moveToWorkspaceDown : .moveToWorkspaceUp)
        case let .focusColumn(next):
            .focus(next ? .right : .left)
        case let .moveColumn(next):
            .moveColumn(next ? .right : .left)
        }
    }

    // The slots a wheel action reads. An empty modifier set means that slot is off.
    struct Modifiers: Equatable {
        var workspace: CGEventFlags = []
        var moveColumnToWorkspace: CGEventFlags = []
        var focusColumn: CGEventFlags = []
        var moveColumn: CGEventFlags = []

        var activeFlags: [CGEventFlags] {
            [workspace, moveColumnToWorkspace, focusColumn, moveColumn].filter { !$0.isEmpty }
        }
    }

    // A wheel turned toward the user (negative deltaY) means "down", like niri WheelScrollDown.
    // A positive deltaX means "right", like the Niri column scroll. `invert` flips both.
    // The scroll modifier keeps priority. Vertical ticks resolve first, then horizontal ticks.
    nonisolated static func resolve(
        modifiers: CGEventFlags,
        deltaX: CGFloat = 0,
        deltaY: CGFloat,
        slots: Modifiers,
        scrollModifier: CGEventFlags?,
        invert: Bool = false
    ) -> MouseWheelAction? {
        if let scrollModifier, MouseEventHandler.modifierFlagsMatch(modifiers, required: scrollModifier) {
            return nil
        }
        if abs(deltaY) > axisEpsilon {
            let next = (deltaY < 0) != invert
            if matches(modifiers, slots.workspace) { return .focusWorkspace(next: next) }
            if matches(modifiers, slots.moveColumnToWorkspace) { return .moveColumnToWorkspace(next: next) }
        }
        if abs(deltaX) > axisEpsilon {
            let next = (deltaX > 0) != invert
            if matches(modifiers, slots.focusColumn) { return .focusColumn(next: next) }
            if matches(modifiers, slots.moveColumn) { return .moveColumn(next: next) }
        }
        return nil
    }

    // The two workspace slots only. Kept for callers that bind no column slots.
    nonisolated static func resolve(
        modifiers: CGEventFlags,
        deltaY: CGFloat,
        workspaceModifier: CGEventFlags,
        columnModifier: CGEventFlags,
        scrollModifier: CGEventFlags?
    ) -> MouseWheelAction? {
        resolve(
            modifiers: modifiers,
            deltaY: deltaY,
            slots: Modifiers(workspace: workspaceModifier, moveColumnToWorkspace: columnModifier),
            scrollModifier: scrollModifier
        )
    }

    private nonisolated static func matches(_ modifiers: CGEventFlags, _ required: CGEventFlags) -> Bool {
        !required.isEmpty && MouseEventHandler.modifierFlagsMatch(modifiers, required: required)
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

    // The horizontal tick of a wheel event. A tick on both axes counts as vertical only.
    nonisolated static func wheelHorizontalDelta(deltaX: CGFloat, deltaY: CGFloat) -> CGFloat {
        abs(deltaY) > 0.001 ? 0 : deltaX
    }

    func wheelActionModifierFlags() -> [CGEventFlags] {
        guard let gestures = controller?.settings.gestures else { return [] }
        return wheelActionSlots(gestures).activeFlags
    }

    func resolvedWheelAction(modifiers: CGEventFlags, deltaX: CGFloat, deltaY: CGFloat) -> MouseWheelAction? {
        guard let gestures = controller?.settings.gestures else { return nil }
        return MouseWheelAction.resolve(
            modifiers: modifiers,
            deltaX: Self.wheelHorizontalDelta(deltaX: deltaX, deltaY: deltaY),
            deltaY: Self.wheelActionDelta(deltaX: deltaX, deltaY: deltaY, modifiers: modifiers),
            slots: wheelActionSlots(gestures),
            scrollModifier: gestures.scrollEnabled ? gestures.scrollModifierKey.cgEventFlag : nil,
            invert: gestures.wheelInvertDirection
        )
    }

    private func wheelActionSlots(_ gestures: GestureSettings) -> MouseWheelAction.Modifiers {
        MouseWheelAction.Modifiers(
            workspace: gestures.wheelWorkspaceModifier.cgEventFlags,
            moveColumnToWorkspace: gestures.wheelMoveColumnModifier.cgEventFlags,
            focusColumn: gestures.wheelColumnModifier.cgEventFlags,
            moveColumn: gestures.wheelColumnMoveModifier.cgEventFlags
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
