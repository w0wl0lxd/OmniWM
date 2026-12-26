// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import OmniWMAutomation
@testable import OmniWMCtl
import OmniWMIPC
import XCTest

final class CLIArgumentBoundaryTests: XCTestCase {
    private func parse(_ words: [String]) throws -> ParsedCLICommand {
        try CLIParser.parse(arguments: ["omniwmctl"] + words)
    }

    private func suggest(_ words: [String]) -> [String] {
        CLICompletionSelector.suggestions(words: ["omniwmctl"] + words)
    }

    func testFieldsRejectEmptyComponentsWithoutChangingColumnOrder() throws {
        let query = ["query", "windows", "--fields"]
        for list in ["", ",id", "id,,title", "title,"] {
            XCTAssertThrowsError(try parse(query + [list]), list)
        }
        XCTAssertEqual(
            try parse(query + ["title,id"]).request.payload,
            .query(IPCQueryRequest(name: .windows, fields: ["title", "id"]))
        )
    }

    func testChannelsRejectHolesAndUnknownNamesInBothModes() {
        for list in ["", ",focus", "focus,,workspace-bar", "focus,", "focus,unknown"] {
            XCTAssertThrowsError(try parse(["subscribe", list]), list)
            XCTAssertThrowsError(try parse(["watch", list, "--exec", "cat"]), list)
        }
    }

    func testChannelsPreserveFirstOccurrenceAndInitialState() throws {
        let request = try parse(["subscribe", "--no-send-initial", "workspace-bar,focus,workspace-bar"])
        XCTAssertEqual(
            request.request.payload,
            .subscribe(IPCSubscribeRequest(channels: [.workspaceBar, .focus], sendInitial: false))
        )
    }

    func testAllAndExplicitChannelsAreExclusiveInEitherOrder() {
        for selection in [["--all", "focus"], ["focus", "--all"]] {
            XCTAssertThrowsError(try parse(["subscribe"] + selection))
            XCTAssertThrowsError(try parse(["watch"] + selection + ["--exec", "cat"]))
        }
    }

    func testOnlyTheWatchExecutableMustBeNonempty() throws {
        let prefix = ["watch", "--all", "--exec"]
        XCTAssertThrowsError(try parse(prefix + ["", "extra"]))
        let child = ["cat", "", "--format", "xml", "--", "--exec"]
        XCTAssertEqual(try parse(prefix + child).watchConfiguration?.childArguments, child)
    }

    func testWindowAndRuleIndicesFollowCommandDecimalSyntax() throws {
        let actions = [
            ["window", "move-column-to-index", "ow_x"],
            ["window", "assign-to-scratchpad", "ow_x"],
            ["rule", "add", "--bundle-id", "com.example.App", "--scratchpad"],
            [
                "rule",
                "replace",
                "B9B137A2-9406-4D68-BD0E-8ED465450413",
                "--bundle-id",
                "com.example.App",
                "--scratchpad"
            ]
        ]
        for action in actions {
            for invalid in ["01", "+1", "-1", "0", " 1", String(Int.max) + "0"] {
                XCTAssertThrowsError(try parse(action + [invalid]), "\(action) \(invalid)")
            }
            XCTAssertNoThrow(try parse(action + ["1"]))
            XCTAssertNoThrow(try parse(action + [String(IPCScratchpadSlots.range.upperBound)]))
        }
        XCTAssertNoThrow(try parse(actions[0] + [String(Int.max)]))
        XCTAssertThrowsError(try parse(actions[1] + [String(Int.max)]))
    }

    func testWorkspaceMovesRespectTheLiteralBoundary() throws {
        let move = ["workspace", "move-to-monitor"]
        for name in ["--force", "--json", "--project"] {
            let target = WorkspaceTarget(resolvingInput: name)
            XCTAssertEqual(
                try parse(move + ["--", name, "left"]).request.payload,
                .workspace(.moveToMonitor(target: target, direction: .left, force: false))
            )
            XCTAssertEqual(
                try parse(move + ["--force", "--", name, "right"]).request.payload,
                .workspace(.moveToMonitor(target: target, direction: .right, force: true))
            )
        }
        XCTAssertThrowsError(try parse(move + ["A", "left", "--", "--force"]))
    }

    func testCompletionsStopAtLiteralAndShellPayloadBoundaries() {
        for words in [
            ["workspace", "rename", "--", "1", "--j"],
            ["shell", "set", "key", "--f"],
            ["shell", "trigger", "widget", "action", "--format", ""]
        ] {
            XCTAssertEqual(suggest(words), [], "\(words)")
        }
    }

    func testCompletedChannelSelectionOffersOnlyRemainingFlags() {
        XCTAssertFalse(suggest(["watch", ""]).contains("--exec"))
        for selection in ["focus", "--all"] {
            XCTAssertEqual(suggest(["watch", selection, ""]), ["--exec", "--no-send-initial", "--reconnect"])
            XCTAssertEqual(suggest(["subscribe", selection, "--reconnect", ""]), ["--no-send-initial"])
        }
    }

    func testOnlyStreamFormatsAreSuggestedForSubscribe() {
        XCTAssertEqual(suggest(["subscribe", "focus", "--format", ""]), ["json", "ndjson"])
        XCTAssertEqual(suggest(["query", "windows", "--format", ""]), CLIOutputFormat.allCases.map(\.rawValue).sorted())
    }

    func testCompletionRejectsInvalidListPrefixesAndWrongSortFamily() {
        XCTAssertEqual(suggest(["query", "windows", "--fields", "unknown,ti"]), [])
        XCTAssertEqual(suggest(["query", "windows", "--fields", "id,,ti"]), [])
        XCTAssertEqual(suggest(["subscribe", "unknown,fo"]), [])
        XCTAssertEqual(suggest(["query", "displays", "--sort", ""]), [])
    }

    func testScratchpadIsAFlagInQueriesAndASlotInRules() {
        XCTAssertEqual(suggest(["query", "windows", "--scratchpad", "--fi"]), ["--fields"])
        XCTAssertEqual(suggest(["query", "windows", "--scratchpad", "--fields", "ti"]), ["title"])
        XCTAssertEqual(suggest(["rule", "add", "--scratchpad", ""]), IPCScratchpadSlots.range.map(String.init).sorted())
    }

    func testApplyTargetExcludesAllAlternatives() {
        for target in [["--focused"], ["--all"], ["--pid", "1"], ["--window", "ow_window"]] {
            XCTAssertEqual(suggest(["rule", "apply"] + target + [""]), [])
        }
    }

    func testRuleReplacementWaitsForAnIdentifier() {
        XCTAssertEqual(suggest(["rule", "replace", ""]), [])
        XCTAssertTrue(suggest(["rule", "replace", "B9B137A2-9406-4D68-BD0E-8ED465450413", ""]).contains("--layout"))
    }

    func testRuleCompletionsRespectScratchpadConflictsInBothDirections() {
        let add = ["rule", "add"]
        let slot = add + ["--scratchpad", "1"]
        XCTAssertEqual(suggest(slot + ["--assign"]), [])
        XCTAssertFalse(suggest(slot + ["--layout", ""]).contains("tile"))
        XCTAssertFalse(suggest(add + ["--layout", "tile", ""]).contains("--scratchpad"))
        XCTAssertFalse(suggest(add + ["--assign-to-workspace", "Code", ""]).contains("--scratchpad"))
        XCTAssertTrue(suggest(add + ["--layout", "float", ""]).contains("--scratchpad"))
    }
}
