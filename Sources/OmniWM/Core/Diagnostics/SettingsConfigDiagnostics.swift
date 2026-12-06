// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

enum SettingsConfigDiagnostics {
    private struct NoticeIssue {
        let kind: DiagnosticsIssue.Kind
        let describesRecovery: Bool
    }

    // `monitors` are the connected displays. They decide whether a gesture conflict exists only on
    // this display set. With no monitors, only the file-wide checks run.
    static func issues(
        directoryURL: URL = SettingsFilePersistence.defaultDirectoryURL,
        notice: SettingsConfigNotice? = nil,
        monitors: [Monitor] = []
    ) -> [DiagnosticsIssue] {
        var issues: [DiagnosticsIssue] = []

        let settingsURL = directoryURL.appendingPathComponent(SettingsFilePersistence.fileName, isDirectory: false)
        if let data = try? Data(contentsOf: settingsURL) {
            issues.append(contentsOf: fileIssues(in: data, settingsURL: settingsURL, monitors: monitors))
        }

        let noticeIssue = notice.flatMap(issue(for:))
        if let noticeIssue {
            issues.append(DiagnosticsIssue(kind: noticeIssue.kind, configFileURL: settingsURL))
        }

        if noticeIssue?.describesRecovery != true,
           SettingsFilePersistence.corruptFileNames.contains(where: { fileName in
               pathEntryExists(at: directoryURL.appendingPathComponent(fileName, isDirectory: false))
           })
        {
            issues.append(DiagnosticsIssue(kind: .settingsFileCorrupt, configFileURL: settingsURL))
        }

        return issues
    }

    // Issues that the file text alone causes. A file that does not decode has none: the
    // notice reports why it was rejected.
    private static func fileIssues(in data: Data, settingsURL: URL, monitors: [Monitor]) -> [DiagnosticsIssue] {
        var issues: [DiagnosticsIssue] = []
        let unknown = SettingsTOMLCodec.unknownKeys(in: data)
        if !unknown.isEmpty {
            let suggestions = Dictionary(
                unknown.compactMap { key in key.suggestion.map { (key.path, $0) } },
                uniquingKeysWith: { first, _ in first }
            )
            issues.append(DiagnosticsIssue(
                kind: .unknownConfigKeys(keyPaths: unknown.map(\.path), suggestions: suggestions),
                configFileURL: settingsURL
            ))
        }

        let clamped = SettingsClampReport.entries(in: data)
        if !clamped.isEmpty {
            issues.append(DiagnosticsIssue(kind: .clampedConfigValues(entries: clamped), configFileURL: settingsURL))
        }

        if let conflict = displayDependentConflict(in: data, monitors: monitors) {
            issues.append(DiagnosticsIssue(
                kind: .gestureConflictOnDisplays(reason: conflict.errorDescription ?? "Trackpad gestures conflict."),
                configFileURL: settingsURL
            ))
        }
        return issues
    }

    // A conflict that only the connected displays create. A file with a conflict on any display
    // set is rejected at load, so the notice reports that one instead.
    private static func displayDependentConflict(in data: Data, monitors: [Monitor]) -> TrackpadGestureConflict? {
        guard !monitors.isEmpty,
              let export = try? SettingsTOMLCodec.decodeForLoad(data).export,
              (try? GestureSettingsValidation.validate(export)) != nil
        else { return nil }
        return GestureSettingsValidation.displayDependentConflict(export, monitorProvider: { monitors })
    }

    private static func issue(for notice: SettingsConfigNotice) -> NoticeIssue? {
        switch notice {
        case let .migrated(report, backupURL):
            guard pathEntryExists(at: backupURL) else { return nil }
            return NoticeIssue(
                kind: .settingsMigrated(report: report, backupURL: backupURL),
                describesRecovery: false
            )
        case let .migrationWriteBlocked(report, backupURL, reason):
            let existingBackupURL = backupURL.flatMap { pathEntryExists(at: $0) ? $0 : nil }
            return NoticeIssue(
                kind: .settingsPersistenceBlocked(
                    reason: ([reason] + report.messages).joined(separator: " "),
                    backupURL: existingBackupURL
                ),
                describesRecovery: false
            )
        case let .unsupportedVersion(found, supported):
            return NoticeIssue(
                kind: .settingsPersistenceBlocked(
                    reason: "schemaVersion \(found) is newer than supported version \(supported).",
                    backupURL: nil
                ),
                describesRecovery: false
            )
        case let .recoveredInvalid(backupURL, reason):
            guard pathEntryExists(at: backupURL) else { return nil }
            return NoticeIssue(
                kind: .settingsRecovered(reason: reason, backupURL: backupURL),
                describesRecovery: true
            )
        case let .persistenceWriteBlocked(reason):
            return NoticeIssue(
                kind: .settingsPersistenceBlocked(reason: reason, backupURL: nil),
                describesRecovery: false
            )
        case let .invalidRejected(reason):
            return NoticeIssue(kind: .settingsInvalidRejected(reason: reason), describesRecovery: false)
        }
    }

    private static func pathEntryExists(at url: URL) -> Bool {
        var fileStatus = stat()
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return Darwin.lstat(path, &fileStatus) == 0
        }
    }
}
