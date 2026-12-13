// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@preconcurrency import AppKit
import Carbon
import Foundation
import IOKit.hidsystem

extension HotkeyCenter {
    func hotkeyHealthFacts() -> HotkeyHealthFacts {
        HotkeyHealthFacts(
            isRunning: isRunning,
            isHyperTriggerActive: hyperTrigger.isActive,
            hyperTriggerTapInstalled: hyperTriggerTap != nil,
            capsLockHyperRemapActive: capsLockHyperRemapActive,
            systemHyperTriggerEnabled: configuration.systemHyperTrigger.isEnabled,
            systemHyperTriggerName: configuration.systemHyperTrigger.humanReadableString,
            systemHyperTriggerFailure: systemHyperTriggerFailure.map { "\($0)" },
            suppressedHotkeyCount: heldTapKeys.suppressedCount,
            registrationFailureCount: registrationFailures.count,
            sideSpecificCount: sideSpecificDispatch.count,
            bindingCount: configuration.bindings.count,
            bindings: Self.bindingFacts(for: configuration.bindings),
            keyboardMode: keyboardModeInput.kind.rawValue
        )
    }

    nonisolated static func bindingFacts(for bindings: [HotkeyBinding]) -> [HotkeyBindingFact] {
        let plan = registrationPlan(for: bindings)
        let plannedSided = Set(plan.sideSpecificRegistrations.map(\.command))
        return bindings.compactMap { binding in
            let trigger = binding.binding
            guard !binding.command.isPresentationLocal, !trigger.isUnassigned else { return nil }
            let route: String = if let failure = plan.failures[binding.command] {
                "unregistered(\(failure))"
            } else if trigger.chordBinding?.sidedModifiers.isEmpty == false, !plannedSided.contains(binding.command) {
                "unregistered(unsupportedKeyCode)"
            } else {
                registeredRoute(for: trigger)
            }
            return HotkeyBindingFact(command: binding.command.displayName, display: trigger.displayString, route: route)
        }
    }

    private nonisolated static func registeredRoute(for trigger: HotkeyTrigger) -> String {
        if trigger.mouseButtonBinding != nil { return "mouse" }
        return trigger.chordBinding?.sidedModifiers.isEmpty == false ? "sided" : "carbon"
    }

    static func decisionLabel(_ decision: HyperTriggerStateMachine.Decision) -> String {
        switch decision {
        case .suppress: "suppress"
        case .passThrough: "passThrough"
        case .inject: "inject"
        case .toggleCapsLock: "toggleCapsLock"
        }
    }

    nonisolated static func inputMonitoringAccessGranted() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    @discardableResult
    nonisolated static func requestInputMonitoringAccess() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    nonisolated static func registrationPlan(for bindings: [HotkeyBinding]) -> HotkeyRegistrationPlan {
        let candidates = bindings.filter { !$0.command.isPresentationLocal && !$0.binding.isUnassigned }

        // The first binding in declaration order keeps a shared chord. Each later binding that
        // overlaps a kept one fails, and the kept command is reported so the UI can mark it.
        var failures: [HotkeyCommand: HotkeyRegistrationFailureReason] = [:]
        var clashWinners = Set<HotkeyCommand>()
        var kept: [HotkeyBinding] = []
        for candidate in candidates {
            if let winner = kept.first(where: { candidate.binding.conflicts(with: $0.binding) }) {
                if winner.command != candidate.command {
                    failures[candidate.command] = .duplicateBinding
                    clashWinners.insert(winner.command)
                }
            } else {
                kept.append(candidate)
            }
        }

        var registrations: [HotkeyPlannedRegistration] = []
        var sideSpecific: [HotkeyPlannedRegistration] = []
        var mouseButtons: [MouseButtonBinding: HotkeyCommand] = [:]
        for candidate in kept {
            switch candidate.binding {
            case let .chord(binding):
                let registration = HotkeyPlannedRegistration(
                    binding: binding, command: candidate.command,
                    repeatWhileHeld: candidate.repeatWhileHeld, onRelease: candidate.onRelease
                )
                if binding.sidedModifiers.isEmpty {
                    registrations.append(registration)
                } else if binding.keyCode < UInt32(HeldTapKeys.slotCapacity) {
                    sideSpecific.append(registration)
                }
            case let .mouseButton(binding):
                mouseButtons[binding] = candidate.command
            case .unassigned,
                 .presentationDefault:
                break
            }
        }

        return HotkeyRegistrationPlan(
            registrations: registrations,
            sideSpecificRegistrations: sideSpecific,
            mouseButtonRegistrations: mouseButtons,
            failures: failures,
            clashWinners: clashWinners
        )
    }
}
