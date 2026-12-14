// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

// Restarts the running copy of OmniWM without an update. It reuses the update installer's relaunch sequence:
// a suspended `open -n` of the running bundle with AppRelaunch.argument, then terminate.
@MainActor
enum AppRelauncher {
    // The installer observes willTerminate to resume the new copy, so it must outlive the call.
    private static var pending: (any AppUpdateInstalling)?

    @discardableResult
    static func relaunch(
        makeInstaller: () -> any AppUpdateInstalling = { AppSelfUpdater(requirement: { "" }) }
    ) -> Bool {
        let installer = makeInstaller()
        pending = installer
        do {
            try installer.relaunch()
            return true
        } catch {
            pending = nil
            Log.diagnostics.error("OmniWM could not relaunch: \(error.localizedDescription)")
            NSSound.beep()
            return false
        }
    }
}
