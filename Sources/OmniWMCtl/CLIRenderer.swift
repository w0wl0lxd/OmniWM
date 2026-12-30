// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

enum CLIOutputDestination: Equatable {
    case standardOutput
    case standardError

    var handle: FileHandle {
        switch self {
        case .standardOutput:
            FileHandle.standardOutput
        case .standardError:
            FileHandle.standardError
        }
    }
}

struct CLIRenderedOutput: Equatable {
    let data: Data
    let destination: CLIOutputDestination
}

enum CLILocalErrorCode: String, Codable, Equatable, Sendable {
    case invalidArguments = "invalid_arguments"
    case transportFailure = "transport_failure"
    case internalError = "internal_error"
}

struct CLILocalFailureEnvelope: Codable, Equatable, Sendable {
    let ok: Bool
    let source: String
    let status: IPCResponseStatus
    let code: CLILocalErrorCode
    let message: String
    let exitCode: Int32

    init(code: CLILocalErrorCode, message: String, exitCode: CLIExitCode) {
        ok = false
        source = "cli"
        status = .error
        self.code = code
        self.message = message
        self.exitCode = exitCode.rawValue
    }
}

enum CLIRenderer {
    static func exitCode(for response: IPCResponse) -> CLIExitCode {
        guard !response.ok else { return .success }

        switch response.code {
        case .internalError:
            return .internalError
        case .disabled,
             .overviewOpen,
             .menuBarCovered,
             .layoutMismatch,
             .protocolMismatch,
             .unauthorized,
             .staleWindowId,
             .notFound,
             .noChange,
             .windowActionFailed,
             .attachedWindow,
             .windowExternallyClaimed,
             .workspaceAssignmentConflict,
             .workspaceStateConflict,
             .captureStateConflict,
             .staleMark,
             .unknownMark,
             .noFocusedWindow,
             .selfSummon,
             .hiddenWindow,
             .unsupportedLayout,
             .duplicateMark,
             .invalidMark,
             .ineligibleWindow,
             .doesNotFit,
             .staleRevision,
             .wrongWorkspace,
             .membershipMismatch,
             .focusConflict,
             .busy,
             .renderFailed,
             .invalidArguments,
             .invalidRequest,
             .none:
            return .rejected
        }
    }

    static func responseOutput(_ response: IPCResponse, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        if format.prefersJSON {
            return CLIRenderedOutput(
                data: try IPCWire.encodeResponseLine(response, prettyPrinted: format.prettyPrintsJSON),
                destination: .standardOutput
            )
        }

        return CLIRenderedOutput(
            data: Data((formattedResponseText(response, format: format) + "\n").utf8),
            destination: .standardOutput
        )
    }

    static func eventOutput(_ event: IPCEventEnvelope, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        CLIRenderedOutput(
            data: try IPCWire.encodeEventLine(event, prettyPrinted: format.prettyPrintsJSON),
            destination: .standardOutput
        )
    }

    static func parseErrorOutput(_ error: CLIParseError, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        switch error {
        case let .usage(text):
            return try localFailureOutput(
                code: .invalidArguments,
                message: text,
                exitCode: .invalidArguments,
                format: format
            )
        }
    }

    static func transportErrorOutput(_ error: Error, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        try localFailureOutput(
            code: .transportFailure,
            message: transportErrorMessage(for: error),
            exitCode: .transportFailure,
            format: format
        )
    }

    static func transportErrorMessage(for error: Error) -> String {
        if let clientError = error as? IPCClientError {
            return "omniwmctl: \(formattedErrorMessage(clientError))"
        }
        let nsError = error as NSError
        let code: POSIXErrorCode? = if let posixError = error as? POSIXError {
            posixError.code
        } else if nsError.domain == NSPOSIXErrorDomain {
            POSIXErrorCode(rawValue: Int32(nsError.code))
        } else {
            nil
        }
        guard let code else {
            return "omniwmctl: \(formattedErrorMessage(error))"
        }
        switch code {
        case .ENOENT,
             .ECONNREFUSED:
            return "omniwmctl: OmniWM is not running or its IPC socket is unavailable (\(IPCSocketPath.resolvedPath()))"
        case .ETIMEDOUT:
            return "omniwmctl: timed out waiting for response from OmniWM"
        case .ECONNRESET,
             .EPIPE:
            return "omniwmctl: connection to OmniWM closed unexpectedly"
        case .EACCES,
             .EPERM:
            return "omniwmctl: permission denied accessing OmniWM IPC socket (\(IPCSocketPath.resolvedPath()))"
        default:
            return "omniwmctl: \(formattedErrorMessage(error))"
        }
    }

    static func internalErrorOutput(_ error: Error, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        try localFailureOutput(
            code: .internalError,
            message: "omniwmctl: \(formattedErrorMessage(error))",
            exitCode: .internalError,
            format: format
        )
    }

    static func formattedErrorMessage(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription,
           !description.isEmpty
        {
            return description
        }
        return String(describing: error)
    }

    static func write(_ output: CLIRenderedOutput) throws {
        try output.destination.handle.write(contentsOf: output.data)
    }

    private static func localFailureOutput(
        code: CLILocalErrorCode,
        message: String,
        exitCode: CLIExitCode,
        format: CLIOutputFormat
    ) throws -> CLIRenderedOutput {
        if format.prefersJSON {
            let envelope = CLILocalFailureEnvelope(code: code, message: message, exitCode: exitCode)
            return CLIRenderedOutput(
                data: try encodeLocalEnvelope(envelope, prettyPrinted: format.prettyPrintsJSON),
                destination: .standardOutput
            )
        }

        let text = message.hasSuffix("\n") ? message : message + "\n"
        return CLIRenderedOutput(data: Data(text.utf8), destination: .standardError)
    }

    private static func formattedResponseText(_ response: IPCResponse, format: CLIOutputFormat) -> String {
        guard response.ok else {
            let status = humanReadableStatus(for: response)
            switch response.result?.payload {
            case let .capture(capture)?:
                return "\(status)\n\(CLIDiagnosticsRenderer.formattedCapture(capture, format: format))"
            case let .windowGather(gather)?:
                return "\(status)\n\(formattedWindowGather(gather, format: format))"
            case let .shellRender(render)?:
                return "\(status)\n\(formattedShellRender(render))"
            default:
                return status
            }
        }
        guard let result = response.result else { return humanReadableStatus(for: response) }
        return formattedPayload(result.payload, format: format)
    }

    private static func formattedPayload(_ payload: IPCResult.Payload, format: CLIOutputFormat) -> String {
        switch payload {
        case let .pong(pong): pong.message
        case let .version(version): humanReadableVersion(version)
        case let .workspaceBar(payload): "workspace-bar monitors: \(payload.monitors.count)"
        case let .activeWorkspace(payload): CLIStateRenderer.formattedActiveWorkspace(payload, format: format)
        case let .focusedMonitor(payload): CLIStateRenderer.formattedFocusedMonitor(payload, format: format)
        case let .apps(payload): CLIStateRenderer.formatAppSummary(payload.apps, format: format)
        case let .focusedWindow(payload): CLIStateRenderer.formattedFocusedWindow(payload, format: format)
        case let .windows(payload): CLIStateRenderer.formattedWindows(payload, format: format)
        case let .unmanagedWindows(payload): formattedUnmanagedWindows(payload, format: format)
        case let .workspaces(payload): CLIStateRenderer.formattedWorkspaces(payload, format: format)
        case let .displays(payload): CLIStateRenderer.formattedDisplays(payload, format: format)
        case let .rules(payload): CLIStateRenderer.formattedRules(payload, format: format)
        case let .ruleActions(payload): formattedRuleActions(payload, format: format)
        case let .queries(payload): formattedQueries(payload, format: format)
        case let .commands(payload): formattedCommands(payload, format: format)
        case let .subscriptions(payload): formattedSubscriptions(payload, format: format)
        case let .capabilities(payload): formattedCapabilities(payload, format: format)
        case let .capture(payload): CLIDiagnosticsRenderer.formattedCapture(payload, format: format)
        case let .subscribed(payload): "subscribed: \(payload.channels.map(\.rawValue).joined(separator: ", "))"
        case let .metrics(payload): CLIDiagnosticsRenderer.formattedMetrics(payload, format: format)
        case let .windowMarks(payload): formattedWindowMarks(payload, format: format)
        case let .windowGather(payload): formattedWindowGather(payload, format: format)
        case let .shellWidgets(payload): formattedShellWidgets(payload, format: format)
        case let .shellRender(payload): formattedShellRender(payload)
        case let .dwindleTree(payload): formattedDwindleTree(payload, format: format)
        case let .inactiveDimming(payload): CLIStateRenderer.formattedInactiveDimming(payload, format: format)
        case let .externalClaims(payload): CLIStateRenderer.formattedExternalClaims(payload, format: format)
        }
    }

    private static func humanReadableStatus(for response: IPCResponse) -> String {
        if response.ok {
            return response.status.rawValue
        }

        if response.code == .protocolMismatch,
           let result = response.result,
           case let .version(version) = result.payload
        {
            let client = OmniWMIPCProtocol.version
            let server = version.protocolVersion
            let app = version.appVersion ?? "unknown"
            return "error: protocol_mismatch (client protocol \(client), server protocol \(server), app \(app))"
        }

        if let code = response.code {
            return "\(response.status.rawValue): \(code.rawValue)"
        }

        return response.status.rawValue
    }

    private static func humanReadableVersion(_ version: IPCVersionResult) -> String {
        let detail = [
            "protocol \(version.protocolVersion)",
            version.gitHash.map { "build \($0)" },
            version.buildConfiguration,
            version.executableSHA256.map { "sha256 \($0.prefix(12))" }
        ].compactMap(\.self).joined(separator: ", ")
        if let appVersion = version.appVersion {
            return "\(appVersion) (\(detail))"
        }
        return detail
    }

    private static func encodeLocalEnvelope(_ envelope: CLILocalFailureEnvelope, prettyPrinted: Bool) throws -> Data {
        var data = try IPCWire.makeEncoder(prettyPrinted: prettyPrinted).encode(envelope)
        data.append(0x0A)
        return data
    }
}
