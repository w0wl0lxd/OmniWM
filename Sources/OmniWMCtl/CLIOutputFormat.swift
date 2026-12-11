// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

enum CLIOutputFormat: String, CaseIterable, Equatable, Sendable {
    case json
    case ndjson
    case table
    case tsv
    case text

    var prefersJSON: Bool {
        self == .json || self == .ndjson
    }

    var prettyPrintsJSON: Bool {
        self == .json
    }

    static func defaultFormat(for command: String?) -> CLIOutputFormat {
        switch command {
        case "query",
             "subscribe":
            .json
        default:
            .text
        }
    }
}

enum CLILocalAction: Equatable, Sendable {
    case help
    case completion(CLIShell)
}

enum CLIInvocation: Equatable, Sendable {
    case remote(IPCRequest)
    case local(CLILocalAction)
}

enum CLIShell: String, CaseIterable, Equatable, Sendable {
    case zsh
    case bash
    case fish
    case nu
}
