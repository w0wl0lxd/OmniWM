// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// The macOS menu bar background is one global preference ("Show menu bar background" in System Settings).
// `system` leaves it alone. The other two write it and remember the earlier value, so `system` can put it back.
enum MenuBarBackground: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case blurred
    case transparent

    var id: String {
        rawValue
    }

    var usesBlurredAppearance: Bool? {
        switch self {
        case .system: nil
        case .blurred: true
        case .transparent: false
        }
    }
}

struct MenuBarBackgroundHold: Codable, Equatable {
    var previous: Bool
}

@MainActor
struct MenuBarBackgroundApplier {
    struct System {
        // Nil when SkyLight lacks the symbol, which turns every apply into a no-op.
        let read: @MainActor () -> Bool?
        let write: @MainActor (Bool) -> Void
        var report: @MainActor (String) -> Void = { Log.shell.notice($0) }

        @MainActor var isAvailable: Bool {
            read() != nil
        }

        static var live: System {
            System(
                read: { SkyLight.shared.menuBarUsesBlurredAppearance() },
                write: { SkyLight.shared.setMenuBarUsesBlurredAppearance($0) }
            )
        }
    }

    let system: System
    let settings: SettingsStore

    init(system: System = .live, settings: SettingsStore) {
        self.system = system
        self.settings = settings
    }

    func apply(_ background: MenuBarBackground) {
        guard let current = system.read() else {
            if background != .system {
                system.report("Menu bar background is unavailable: SkyLight lacks SLSSetMenuBarUseBlurredAppearance")
            }
            return
        }
        guard let desired = background.usesBlurredAppearance else {
            guard let hold = settings.menuBarBackgroundHold else { return }
            if current != hold.previous { system.write(hold.previous) }
            settings.menuBarBackgroundHold = nil
            return
        }
        if settings.menuBarBackgroundHold == nil {
            settings.menuBarBackgroundHold = MenuBarBackgroundHold(previous: current)
            settings.flushRuntimeState()
        }
        if current != desired { system.write(desired) }
    }
}

extension SkyLight {
    func menuBarUsesBlurredAppearance() -> Bool? {
        guard spaces.setMenuBarUseBlurredAppearance != nil else { return nil }
        return spaces.getMenuBarUseBlurredAppearance?()
    }

    func setMenuBarUsesBlurredAppearance(_ blurred: Bool) {
        spaces.setMenuBarUseBlurredAppearance?(blurred)
    }
}
