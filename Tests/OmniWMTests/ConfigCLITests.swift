// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWMCtl
import OmniWMIPC
import XCTest

final class ConfigCLITests: XCTestCase {
    private enum TestFailure: Error {
        case unexpectedPayload
    }

    func testParserBuildsEachActionAndNormalizesTheFilePath() throws {
        XCTAssertEqual(try parse(["status"]), IPCConfigRequest(name: .status))
        XCTAssertEqual(try parse(["reload"]), IPCConfigRequest(name: .reload))
        XCTAssertEqual(try parse(["validate"]), IPCConfigRequest(name: .validate))
        XCTAssertEqual(
            try parse(["validate", "--file", "/tmp/a/../settings.toml"]),
            IPCConfigRequest(name: .validate, file: "/tmp/settings.toml")
        )
        let relative = try XCTUnwrap(parse(["validate", "--file", "settings.toml"]).file)
        XCTAssertTrue(relative.hasPrefix("/"), relative)
        XCTAssertTrue(relative.hasSuffix("/settings.toml"), relative)
    }

    func testParserUsesTextByDefaultAndHonorsJSON() throws {
        let text = try CLIParser.parse(arguments: ["omniwmctl", "config", "status"])
        XCTAssertEqual(text.outputFormat, .text)
        XCTAssertEqual(text.request.kind, .config)
        let json = try CLIParser.parse(arguments: [
            "omniwmctl",
            "config",
            "validate",
            "--json",
            "--file",
            "/tmp/s.toml"
        ])
        XCTAssertEqual(json.outputFormat, .json)
    }

    func testParserRejectsMalformedInvocations() {
        let invocations = [
            [],
            ["bogus"],
            ["status", "--file", "/tmp/s.toml"],
            ["reload", "--file", "/tmp/s.toml"],
            ["validate", "--file"],
            ["validate", "--file", ""],
            ["validate", "--file", "--other"],
            ["validate", "--file", "/tmp/a", "--file", "/tmp/b"],
            ["validate", "/tmp/s.toml"],
            ["status", "extra"]
        ]
        for invocation in invocations {
            XCTAssertThrowsError(
                try CLIParser.parse(arguments: ["omniwmctl", "config"] + invocation),
                "\(invocation)"
            ) {
                XCTAssertEqual($0 as? CLIParseError, .usage(CLIParser.usageText), "\(invocation)")
            }
        }
    }

    func testHelpAndDiscoveryTablesShowTheConfigDescriptors() throws {
        let paths = IPCAutomationManifest.configActionDescriptors.map(\.path)
        XCTAssertEqual(paths, ["config status", "config validate [--file <path>]", "config reload"])
        for path in paths {
            XCTAssertTrue(CLIParser.usageText.contains("  omniwmctl \(path)"), path)
        }

        let commands = IPCCommandsQueryResult(
            commands: [],
            workspaceActions: [],
            windowActions: [],
            windowMarkActions: [],
            windowGatherActions: [],
            shellActions: [],
            configActions: IPCAutomationManifest.configActionDescriptors
        )
        let commandsText = try render(.success(id: "commands", kind: .query, result: IPCResult(commands: commands)))
        XCTAssertTrue(commandsText.contains("config validate [--file <path>]"), commandsText)

        let capabilities = IPCCapabilitiesQueryResult(
            appVersion: "test",
            authorizationRequired: true,
            windowIdScope: "session",
            queries: [],
            commands: [],
            captureActions: [],
            ruleActions: [],
            workspaceActions: [],
            windowActions: [],
            windowMarkActions: [],
            windowGatherActions: [],
            shellActions: [],
            subscriptions: [],
            configActions: IPCAutomationManifest.configActionDescriptors
        )
        let capabilitiesText = try render(
            .success(id: "capabilities", kind: .query, result: IPCResult(capabilities: capabilities)),
            format: .tsv
        )
        XCTAssertTrue(capabilitiesText.contains("config-actions\t3"), capabilitiesText)
    }

    func testCompletionOffersActionsAndTheFileFlag() {
        XCTAssertTrue(CLICompletionCatalog.topLevelCommands.contains("config"))
        XCTAssertEqual(CLICompletionCatalog.configActionNames, ["status", "validate", "reload"])
        XCTAssertTrue(CLICompletionCatalog.valueFlags.contains("--file"))
        XCTAssertEqual(
            CLICompletionSelector.suggestions(words: ["omniwmctl", "config", ""]),
            ["reload", "status", "validate"]
        )
        XCTAssertEqual(CLICompletionSelector.suggestions(words: ["omniwmctl", "config", "va"]), ["validate"])
        XCTAssertEqual(
            CLICompletionSelector.suggestions(words: ["omniwmctl", "config", "validate", "--"]),
            ["--file", "--format", "--json"]
        )
        XCTAssertEqual(
            CLICompletionSelector.suggestions(words: ["omniwmctl", "config", "status", "--"]),
            ["--format", "--json"]
        )
    }

    func testStatusRendersKeysClampsAndIssuesAndExitsZero() throws {
        let report = IPCConfigResult(
            action: .status,
            outcome: .ok,
            filePath: "/tmp/settings.toml",
            schemaVersion: 5,
            unknownKeys: [
                IPCConfigUnknownKey(path: "niri.infinteLoop", suggestion: "niri.infiniteLoop"),
                IPCConfigUnknownKey(path: "bogus")
            ],
            clampedValues: [IPCConfigClampedValue(
                key: "gestures.wheelActionCooldownMs",
                value: "5000",
                applied: "2000"
            )],
            issues: [IPCConfigIssue(id: "clamped-config-values", severity: "warning", message: "adjusted")]
        )
        let response = IPCResponse.success(id: "config", kind: .config, result: IPCResult(config: report))

        let text = try render(response, format: .tsv)

        XCTAssertTrue(text.contains("outcome\tok"), text)
        XCTAssertTrue(text.contains("schema-version\t5"), text)
        XCTAssertTrue(text.contains("unknown-key\tniri.infinteLoop (did you mean niri.infiniteLoop?)"), text)
        XCTAssertTrue(text.contains("unknown-key\tbogus"), text)
        XCTAssertTrue(text.contains("clamped-value\tgestures.wheelActionCooldownMs = 5000, applied as 2000"), text)
        XCTAssertTrue(text.contains("issue-warning\tclamped-config-values: adjusted"), text)
        XCTAssertEqual(CLIRenderer.exitCode(for: response), .success)
    }

    func testRejectedFileRendersTheReasonAndExitsNonzero() throws {
        let report = IPCConfigResult(
            action: .validate,
            outcome: .rejected,
            filePath: "/tmp/settings.toml",
            reason: "gestures.fingerCount: invalid"
        )
        let response = IPCResponse.failure(
            id: "config",
            kind: .config,
            code: .configInvalid,
            result: IPCResult(config: report)
        )

        let text = try render(response, format: .tsv)

        XCTAssertTrue(text.hasPrefix("error: config_invalid\nFIELD\tVALUE\n"), text)
        XCTAssertTrue(text.contains("reason\tgestures.fingerCount: invalid"), text)
        XCTAssertEqual(CLIRenderer.exitCode(for: response), .rejected)
        let output = try CLIRenderer.responseOutput(response, format: .json)
        XCTAssertEqual(try IPCWire.decodeResponse(from: output.data), response)
    }

    private func parse(_ arguments: [String]) throws -> IPCConfigRequest {
        let parsed = try CLIParser.parse(arguments: ["omniwmctl", "config"] + arguments)
        guard case let .config(request) = parsed.request.payload else {
            throw TestFailure.unexpectedPayload
        }
        return request
    }

    private func render(_ response: IPCResponse, format: CLIOutputFormat = .text) throws -> String {
        String(decoding: try CLIRenderer.responseOutput(response, format: format).data, as: UTF8.self)
    }
}
