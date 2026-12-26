// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension HotkeyCommand {
    var retargetsWorkspaceSlide: Bool {
        switch self {
        case .workspace(.switchTo),
             .workspace(.switchSlot),
             .workspace(.next),
             .workspace(.previous),
             .workspace(.backAndForth): true
        default: false
        }
    }

    var mayStartWorkspaceSlide: Bool {
        switch self {
        case .focusNavigation(.windowOrWorkspaceDown),
             .focusNavigation(.windowOrWorkspaceUp): true
        default: retargetsWorkspaceSlide
        }
    }
}

@MainActor
final class WorkspaceSlideIntentMonitor {
    private let onIntent: () -> Void
    private var modifiers: Set<UInt32> = []
    private var held: UInt32 = 0
    private var localMonitor: Any?
    private var globalMonitor: Any?

    init(onIntent: @escaping () -> Void) {
        self.onIntent = onIntent
    }

    isolated deinit {
        stop()
    }

    func updateBindings(_ bindings: [HotkeyBinding]) {
        modifiers = Set(bindings.lazy.filter(\.command.mayStartWorkspaceSlide).compactMap { binding in
            switch binding.binding {
            case let .chord(chord): chord.modifiers
            case let .mouseButton(button): button.modifiers
            case .unassigned,
                 .presentationDefault: nil
            }
        }.filter { $0 != 0 })
    }

    func start() {
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.handleFlagsChanged(rawFlags: UInt64(event.modifierFlags.rawValue))
                return event
            }
        }
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handleFlagsChanged(rawFlags: UInt64(event.modifierFlags.rawValue))
                }
            }
        }
    }

    func stop() {
        for monitor in [localMonitor, globalMonitor].compactMap(\.self) {
            NSEvent.removeMonitor(monitor)
        }
        localMonitor = nil
        globalMonitor = nil
        held = 0
    }

    func handleFlagsChanged(rawFlags: UInt64) {
        let current = ModifierFlagMask.carbonModifiers(independent: rawFlags)
        guard current != held else { return }
        held = current
        if modifiers.contains(current) { onIntent() }
    }
}
