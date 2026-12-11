// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SettingsStore {
    func recordIPCStartResult(failed: Bool) {
        ipcStartFailed = failed
    }

    func recordFailedIPCStart() {
        recordIPCStartResult(failed: true)
    }

    func attemptIPCStart(_ start: () throws -> Void) -> Error? {
        do {
            try start()
            recordIPCStartResult(failed: false)
            return nil
        } catch {
            recordIPCStartResult(failed: true)
            return error
        }
    }

    func loadPersistedWindowRestoreCatalog() -> PersistedWindowRestoreCatalog {
        runtimeState.windowRestoreCatalog ?? .empty
    }

    func savePersistedWindowRestoreCatalog(_ catalog: PersistedWindowRestoreCatalog) {
        runtimeState.windowRestoreCatalog = catalog.entries.isEmpty ? nil : catalog
    }
}
