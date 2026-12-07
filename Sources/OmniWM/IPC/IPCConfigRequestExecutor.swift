// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

// Answers `omniwmctl config status|validate|reload`. Status and validate never change settings.
// Reload applies the file through the same path as a live edit, so a rejected file keeps the
// current settings.
@MainActor
struct IPCConfigRequestExecutor {
    static let maximumFileBytes = 4 * 1024 * 1024

    private struct Header {
        let action: IPCConfigActionName
        let outcome: IPCConfigOutcome
        var reason: String?
        var writesBlocked = false
        var applied = false
    }

    private let controller: WMController

    init(controller: WMController) {
        self.controller = controller
    }

    func response(for request: IPCConfigRequest, id: String) -> IPCResponse {
        if request.file != nil, request.name != .validate {
            return .failure(id: id, kind: .config, code: .invalidArguments)
        }
        switch request.name {
        case .status:
            return Self.response(for: liveReport(action: .status, applied: false), id: id)
        case .validate:
            return validate(file: request.file, id: id)
        case .reload:
            return reload(id: id)
        }
    }

    private func reload(id: String) -> IPCResponse {
        let readable = controller.settings.reloadSettingsFromDisk()
        guard readable else {
            let report = unreadable(
                action: .reload,
                url: controller.settings.settingsFileURL,
                reason: "The settings file does not exist or cannot be read."
            )
            return Self.response(for: report, id: id)
        }
        let applied = controller.settings.configNotice?.keepsPreviousSettings != true
        return Self.response(for: liveReport(action: .reload, applied: applied), id: id)
    }

    private func validate(file: String?, id: String) -> IPCResponse {
        let url: URL
        if let file {
            guard file.hasPrefix("/"), !file.contains("\0") else {
                return .failure(id: id, kind: .config, code: .invalidArguments)
            }
            url = URL(fileURLWithPath: file).standardizedFileURL
        } else {
            url = controller.settings.settingsFileURL
        }
        let data: Data
        switch Self.readFile(at: url) {
        case let .success(contents):
            data = contents
        case let .failure(failure):
            return Self.response(for: unreadable(action: .validate, url: url, reason: failure.reason), id: id)
        }

        let verdict = SettingsFileValidation.verdict(for: data)
        let (outcome, reason) = Self.interpret(verdict)
        let analysis = SettingsFileAnalysis(data: data)
        let report = fileReport(
            Header(action: .validate, outcome: outcome, reason: reason),
            url: url,
            data: data,
            analysis: analysis,
            issues: SettingsConfigDiagnostics.fileIssues(
                analysis: analysis,
                settingsURL: url,
                monitors: controller.workspaceManager.monitors
            )
        )
        return Self.response(for: report, id: id)
    }

    private static func interpret(_ verdict: SettingsFileValidation.Verdict) -> (IPCConfigOutcome, String?) {
        switch verdict {
        case .valid: (.ok, nil)
        case .wouldMigrate: (.migrated, nil)
        case let .rejected(reason): (.rejected, reason)
        case let .unsupportedVersion(reason): (.blocked, reason)
        }
    }

    private func liveReport(action: IPCConfigActionName, applied: Bool) -> IPCConfigResult {
        let settings = controller.settings
        let url = settings.settingsFileURL
        let notice = settings.configNotice
        let data = (try? Self.readFile(at: url).get()) ?? Data()
        let analysis = SettingsFileAnalysis(data: data)
        let issues = SettingsConfigDiagnostics.issues(
            directoryURL: url.deletingLastPathComponent(),
            notice: notice,
            monitors: controller.workspaceManager.monitors,
            analysis: analysis
        )
        let header = Header(
            action: action,
            outcome: notice?.ipcOutcome ?? .ok,
            reason: notice?.reason,
            writesBlocked: settings.settingsWritesBlocked,
            applied: applied
        )
        return fileReport(header, url: url, data: data, analysis: analysis, issues: issues)
    }

    private func fileReport(
        _ header: Header,
        url: URL,
        data: Data,
        analysis: SettingsFileAnalysis,
        issues: [DiagnosticsIssue]
    ) -> IPCConfigResult {
        IPCConfigResult(
            action: header.action,
            outcome: header.outcome,
            filePath: url.path,
            schemaVersion: SettingsTOMLCodec.declaredSchemaVersion(in: data),
            reason: header.reason,
            writesBlocked: header.writesBlocked,
            applied: header.applied,
            unknownKeys: analysis.unknownKeys.map {
                IPCConfigUnknownKey(path: $0.path, suggestion: $0.suggestion)
            },
            clampedValues: analysis.clampedValues.map {
                IPCConfigClampedValue(key: $0.key, value: $0.value, applied: $0.applied)
            },
            issues: issues.map { issue in
                IPCConfigIssue(
                    id: issue.id,
                    severity: issue.severity == .critical ? "critical" : "warning",
                    message: issue.message
                )
            }
        )
    }

    private func unreadable(action: IPCConfigActionName, url: URL, reason: String) -> IPCConfigResult {
        IPCConfigResult(
            action: action,
            outcome: .unreadable,
            filePath: url.path,
            reason: reason,
            writesBlocked: controller.settings.settingsWritesBlocked
        )
    }

    // A rejected or unreadable file fails the request, so scripts see a nonzero exit status. The
    // result still travels with the failure so the reason reaches the caller.
    static func response(for report: IPCConfigResult, id: String) -> IPCResponse {
        let result = IPCResult(config: report)
        switch report.outcome {
        case .ok,
             .migrated,
             .recovered:
            return .success(id: id, kind: .config, status: report.applied ? .executed : .success, result: result)
        case .rejected:
            return report.action == .status
                ? .success(id: id, kind: .config, result: result)
                : .failure(id: id, kind: .config, code: .configInvalid, result: result)
        case .blocked:
            return report.action == .status || report.applied
                ? .success(id: id, kind: .config, status: report.applied ? .executed : .success, result: result)
                : .failure(id: id, kind: .config, code: .configInvalid, result: result)
        case .unreadable:
            return .failure(id: id, kind: .config, code: .notFound, result: result)
        }
    }

    struct ReadFailure: Error {
        let reason: String
    }

    // Reads at most `maximumFileBytes` from a regular file. A larger file is refused unread.
    static func readFile(at url: URL) -> Result<Data, ReadFailure> {
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true
        else {
            return .failure(ReadFailure(reason: "\(url.path) is not a readable regular file."))
        }
        if let size = values.fileSize, size > maximumFileBytes {
            return .failure(ReadFailure(reason: "\(url.path) is larger than \(maximumFileBytes) bytes."))
        }
        do {
            return try .success(Data(contentsOf: resolved))
        } catch {
            return .failure(ReadFailure(reason: "\(url.path) cannot be read: \(error.localizedDescription)"))
        }
    }
}

extension SettingsConfigNotice {
    fileprivate var ipcOutcome: IPCConfigOutcome {
        switch self {
        case .migrated: .migrated
        case .recoveredInvalid: .recovered
        case .invalidRejected: .rejected
        case .migrationWriteBlocked,
             .unsupportedVersion,
             .persistenceWriteBlocked: .blocked
        }
    }

    // A rejected or unsupported file leaves the current settings in place.
    fileprivate var keepsPreviousSettings: Bool {
        switch self {
        case .invalidRejected,
             .unsupportedVersion: true
        case .migrated,
             .migrationWriteBlocked,
             .recoveredInvalid,
             .persistenceWriteBlocked: false
        }
    }

    fileprivate var reason: String? {
        switch self {
        case let .invalidRejected(reason),
             let .recoveredInvalid(_, reason),
             let .persistenceWriteBlocked(reason),
             let .migrationWriteBlocked(_, _, reason):
            reason
        case .unsupportedVersion:
            blockingReason
        case .migrated:
            nil
        }
    }
}
