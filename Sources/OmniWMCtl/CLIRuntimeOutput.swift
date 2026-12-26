// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import OmniWMIPC

enum CLIRuntimeOutput {
    static func reportSubscriptionError(_ error: Error, format: CLIOutputFormat) -> Int32 {
        switch error {
        case is CancellationError:
            return CLIExitCode.success.rawValue
        case let error as CLIWatchChild.Failure:
            if Task.isCancelled {
                return CLIExitCode.success.rawValue
            }
            switch error {
            case let .childLaunch(underlying):
                return reportInternalError(underlying, format: format)
            }
        default:
            if Task.isCancelled {
                return CLIExitCode.success.rawValue
            }
            return report(error, format: format)
        }
    }

    static func reportParseError(_ error: CLIParseError, format: CLIOutputFormat) -> Int32 {
        writeLocalFailure(
            try? CLIRenderer.parseErrorOutput(error, format: format),
            outputFormat: format,
            code: .invalidArguments,
            exitCode: .invalidArguments,
            fallbackMessage: CLIParser.usageText
        )
        return CLIExitCode.invalidArguments.rawValue
    }

    static func report(_ error: Error, format: CLIOutputFormat) -> Int32 {
        if isTransportError(error) {
            writeLocalFailure(
                try? CLIRenderer.transportErrorOutput(error, format: format),
                outputFormat: format,
                code: .transportFailure,
                exitCode: .transportFailure,
                fallbackMessage: CLIRenderer.transportErrorMessage(for: error)
            )
            return CLIExitCode.transportFailure.rawValue
        }
        return reportInternalError(error, format: format)
    }

    static func reportInternalError(_ error: Error, format: CLIOutputFormat) -> Int32 {
        writeLocalFailure(
            try? CLIRenderer.internalErrorOutput(error, format: format),
            outputFormat: format,
            code: .internalError,
            exitCode: .internalError,
            fallbackMessage: "omniwmctl: \(CLIRenderer.formattedErrorMessage(error))"
        )
        return CLIExitCode.internalError.rawValue
    }

    private static func writeLocalFailure(
        _ rendered: CLIRenderedOutput?,
        outputFormat: CLIOutputFormat,
        code: CLILocalErrorCode,
        exitCode: CLIExitCode,
        fallbackMessage: String
    ) {
        if let rendered {
            try? CLIRenderer.write(rendered)
            return
        }

        if outputFormat.prefersJSON {
            try? FileHandle.standardOutput.write(
                contentsOf: minimalJSONFailure(
                    code: code,
                    exitCode: exitCode,
                    message: fallbackMessage,
                    prettyPrinted: outputFormat.prettyPrintsJSON
                )
            )
            return
        }

        let text = fallbackMessage.hasSuffix("\n") ? fallbackMessage : fallbackMessage + "\n"
        try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
    }

    static func minimalJSONFailure(
        code: CLILocalErrorCode,
        exitCode: CLIExitCode,
        message: String,
        prettyPrinted: Bool = true
    ) -> Data {
        let escapedMessage = jsonEscaped(message)
        let json: String
        if prettyPrinted {
            json = """
            {
              "code" : "\(code.rawValue)",
              "exitCode" : \(exitCode.rawValue),
              "message" : "\(escapedMessage)",
              "ok" : false,
              "source" : "cli",
              "status" : "error"
            }
            """
        } else {
            json = #"{"code":"\#(code.rawValue)","exitCode":\#(exitCode.rawValue),"#
                + #""message":"\#(escapedMessage)","ok":false,"source":"cli","status":"error"}"#
        }
        return Data((json + "\n").utf8)
    }

    static func jsonEscaped(_ string: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(string.utf8.count)
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22:
                escaped += "\\\""
            case 0x5C:
                escaped += "\\\\"
            case 0x08:
                escaped += "\\b"
            case 0x0C:
                escaped += "\\f"
            case 0x0A:
                escaped += "\\n"
            case 0x0D:
                escaped += "\\r"
            case 0x09:
                escaped += "\\t"
            case 0x00 ..< 0x20:
                escaped += "\\u00"
                let value = scalar.value
                let high = value >> 4
                let low = value & 0xF
                escaped.unicodeScalars.append(UnicodeScalar(high < 10 ? high + 48 : high + 87)!)
                escaped.unicodeScalars.append(UnicodeScalar(low < 10 ? low + 48 : low + 87)!)
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    static func isTransportError(_ error: Error) -> Bool {
        if error is IPCClientError || error is POSIXError {
            return true
        }

        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain
    }

    static func writeNotice(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }
}
