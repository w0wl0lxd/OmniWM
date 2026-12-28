// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

struct CLINormalizedArguments {
    private static let queryValueFlags: Set<String> = Set(
        ["--fields", "--sort"] + IPCQuerySelectorName.allCases.filter(\.expectsValue).map(\.flag)
    )
    private static let ruleDefinitionValueFlags: Set<String> = Set(
        IPCAutomationManifest.ruleDefinitionOptionDescriptors
            .filter { $0.valuePlaceholder != nil }
            .map(\.flag)
    )
    private static let ruleApplyValueFlags: Set<String> = Set(
        (IPCAutomationManifest.ruleActionDescriptor(for: .apply)?.options ?? [])
            .filter { $0.valuePlaceholder != nil }
            .map(\.flag)
    )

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
        var expectingOptionValue = false
        var index = 1

        while index < rawArguments.count {
            let argument = rawArguments[index]

            if expectingOptionValue {
                filteredArguments.append(argument)
                expectingOptionValue = false
                index += 1
                continue
            }

            if Self.isPositionalPayloadRemainder(for: filteredArguments, nextToken: argument) {
                filteredArguments.append(contentsOf: rawArguments[index...])
                break
            }

            if argument == "--" {
                endOfOptionsIndex = filteredArguments.count
                filteredArguments.append(contentsOf: rawArguments[(index + 1)...])
                break
            }

            if let consumed = Self.consumeFormatOption(
                in: rawArguments,
                at: index,
                outputFormat: &outputFormat,
                hasInvalidFormat: &hasInvalidFormat
            ) {
                index += consumed
                continue
            }

            expectingOptionValue = Self.expectsOptionValue(argument, for: filteredArguments)
            filteredArguments.append(argument)
            index += 1
        }

        self.arguments = filteredArguments
        self.outputFormat = outputFormat
        self.hasInvalidFormat = hasInvalidFormat
        self.endOfOptionsIndex = endOfOptionsIndex
    }

    private static func consumeFormatOption(
        in rawArguments: [String],
        at index: Int,
        outputFormat: inout CLIOutputFormat?,
        hasInvalidFormat: inout Bool
    ) -> Int? {
        let argument = rawArguments[index]
        if argument == "--json" {
            outputFormat = .json
            return 1
        }
        guard argument == "--format" else { return nil }
        guard index + 1 < rawArguments.count else {
            hasInvalidFormat = true
            return 1
        }
        if let format = CLIOutputFormat(rawValue: rawArguments[index + 1]) {
            outputFormat = format
        } else {
            hasInvalidFormat = true
        }
        return 2
    }

    private static func expectsOptionValue(_ token: String, for parsed: [String]) -> Bool {
        guard parsed.count >= 2 else { return false }
        switch parsed[0] {
        case "query":
            return queryValueFlags.contains(token)
        case "rule":
            switch parsed[1] {
            case "add":
                return ruleDefinitionValueFlags.contains(token)
            case "replace":
                return parsed.count >= 3 && ruleDefinitionValueFlags.contains(token)
            case "apply":
                return ruleApplyValueFlags.contains(token)
            default:
                return false
            }
        case "window":
            return parsed[1] == "gather" && token == CLIParser.windowGatherReachFlag
        default:
            return false
        }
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
