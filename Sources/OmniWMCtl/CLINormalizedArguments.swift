// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

struct CLINormalizedArguments {
    let arguments: [String]
    let outputFormat: CLIOutputFormat?
    let hasInvalidFormat: Bool
    let endOfOptionsIndex: Int?

    var effectiveFormat: CLIOutputFormat {
        outputFormat ?? CLIOutputFormat.defaultFormat(for: arguments.first)
    }

    init(arguments rawArguments: [String]) {
        var filteredArguments: [String] = []
        var outputFormat: CLIOutputFormat?
        var hasInvalidFormat = false
        var endOfOptionsIndex: Int?
        var index = 1

        while index < rawArguments.count {
            let argument = rawArguments[index]

            if Self.isPositionalPayloadRemainder(for: filteredArguments, nextToken: argument) {
                filteredArguments.append(contentsOf: rawArguments[index...])
                break
            }

            if argument == "--" {
                endOfOptionsIndex = filteredArguments.count
                filteredArguments.append(contentsOf: rawArguments[(index + 1)...])
                break
            }

            if argument == "--format" {
                if index + 1 < rawArguments.count,
                   let format = CLIOutputFormat(rawValue: rawArguments[index + 1])
                {
                    outputFormat = format
                    index += 2
                } else {
                    hasInvalidFormat = true
                    index += index + 1 < rawArguments.count ? 2 : 1
                }
                continue
            }

            if argument == "--json" {
                outputFormat = .json
                index += 1
                continue
            }

            filteredArguments.append(argument)
            index += 1
        }

        self.arguments = filteredArguments
        self.outputFormat = outputFormat
        self.hasInvalidFormat = hasInvalidFormat
        self.endOfOptionsIndex = endOfOptionsIndex
    }

    private static func isPositionalPayloadRemainder(for parsed: [String], nextToken: String) -> Bool {
        (parsed.first == "watch" && nextToken == "--exec") || isShellPayload(parsed)
    }

    static func isShellPayload(_ parsed: [String]) -> Bool {
        guard parsed.first == "shell", parsed.count >= 2 else { return false }
        switch parsed[1] {
        case "set": return parsed.count >= 3
        case "trigger": return parsed.count >= 4
        default: return false
        }
    }
}
