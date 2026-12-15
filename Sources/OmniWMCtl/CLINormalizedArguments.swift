// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

struct CLINormalizedArguments {
    let arguments: [String]
    let outputFormat: CLIOutputFormat?
    let hasInvalidFormat: Bool
    let endOfOptionsIndex: Int?

    init(arguments: [String]) {
        let rawArguments = Array(arguments.dropFirst())

        var filteredArguments: [String] = []
        var outputFormat: CLIOutputFormat?
        var hasInvalidFormat = false
        var endOfOptionsIndex: Int?
        var index = 0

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
        guard let command = parsed.first else {
            return false
        }
        if command == "watch", nextToken == "--exec" {
            return true
        }
        if command == "shell", parsed.count >= 2 {
            switch parsed[1] {
            case "set":
                return parsed.count >= 3
            case "trigger":
                return parsed.count >= 4
            default:
                return false
            }
        }
        return false
    }
}
