// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension SettingsFilePersistence {
    func observeChange(affectedBy url: URL? = nil) {
        guard let changed = changedFiles(affectedBy: url), changed != readingFiles,
              let fingerprint = changed[fileURL]?.targetFingerprint else { return }
        observeTask?.cancel()
        readingFiles = changed
        let entry = fileURL
        observeTask = Task { @MainActor [weak self] in
            let result = await SettingsLuauEvaluator.shared.read(entry, fingerprint: fingerprint)
            guard !Task.isCancelled, let self else { return }
            readingFiles = nil
            guard changed.isCurrent else {
                observeChange()
                return
            }
            if let outcome = accept(SettingsLuauLoad(result), fingerprint: fingerprint) { publish(outcome) }
        }
    }

    func changedFiles(affectedBy event: URL? = nil) -> SettingsFileVersions? {
        var current = files
        let affected = event.map(observation.filesAffected(by:)) ?? Set(files.keys).union([fileURL])
        for url in affected
            where url == fileURL || files[url] != nil { current[url] = ConfigScriptFileVersion(at: url) }
        observation.refresh(files: current.mapValues(\.targetFingerprint))
        guard current != files else { return nil }
        formulaAfterSave = nil
        confirmation.discard()
        if current[fileURL]?.targetFingerprint == nil {
            observeTask?.cancel()
            readingFiles = nil
            files = current
            if writeBlockNotice?.tomlImportFailure == nil, document != nil || writeBlockNotice != nil {
                let reason = "settings.luau is missing. Restore the file or create a new settings file."
                writeBlockNotice = .persistenceWriteBlocked(reason: reason)
                onSaveNotice?(.invalidRejected(reason: reason))
            }
            return nil
        }
        return current
    }

    func handlePossibleSettingsFileChange() {
        guard changedFiles() != nil, let outcome = reloadOutcomeIfChanged() else { return }
        publish(outcome)
    }

    func publish(_ outcome: SettingsFileLoadOutcome) {
        if outcome.export != nil {
            saveTask?.cancel()
            saveTask = nil
            pendingSave = nil
        }
        onExternalChange?(outcome)
    }
}
