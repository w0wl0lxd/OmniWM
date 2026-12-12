// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SettingsFilePersistence {
    // Coalesce rapid edits (for example, a slider drag) so we encode and write once after the burst.
    // A restart limit bounds the wait under a continuous stream of changes.
    func waitDebounceWindow() async -> Bool {
        var restarts = 0
        while !Task.isCancelled {
            let revision = saveRevision
            do {
                try await debounce.sleep(debounce.delay)
            } catch {
                return false
            }
            guard !Task.isCancelled else { return false }
            if revision == saveRevision
                || restarts >= Self.maxDebounceRestarts
                || pendingSave?.prepared?.patch.question != nil
            {
                return true
            }
            restarts += 1
        }
        return false
    }

    func waitForPendingSave() async {
        await saveTask?.value
    }

    func nextDebouncedPendingSave() async -> Save? {
        guard let current = pendingSave, !Task.isCancelled else { return nil }
        if current.prepared?.patch.question == nil, !(await waitDebounceWindow()) {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        return pendingSave
    }

    func finishPendingSaveCycle(_ save: Save) {
        guard save.revision == pendingSave?.revision else { return }
        pendingSave = nil
        if let desired = formulaAfterSave {
            formulaAfterSave = nil
            scheduleSave(desired.export, originsSincePending: desired.origins)
        }
    }
}
