// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class OmniWMURLRouterTests: XCTestCase {
    private func parse(_ text: String) throws -> Result<IPCRequest, OmniWMURLError> {
        OmniWMURLRouter.request(for: try XCTUnwrap(URL(string: text)), id: "test")
    }

    private func command(_ words: [String]) throws -> IPCRequest {
        IPCRequest(id: "test", command: try XCTUnwrap(IPCCommandRequest(commandWords: words)))
    }

    func testPathWordsBuildTheSameCommandAsTheCLI() throws {
        let result = try parse("omniwm://command/switch-workspace/3")

        XCTAssertEqual(try result.get(), try command(["switch-workspace", "3"]))
    }

    func testQueryValuesAreAppendedAsArgumentsInOrder() throws {
        let result = try parse("omniwm://command/switch-workspace?id=3")

        XCTAssertEqual(try result.get(), try command(["switch-workspace", "3"]))
        XCTAssertEqual(try parse("omniwm://command/focus?direction=left").get(), try command(["focus", "left"]))
    }

    func testFocusWorkspaceByNameUsesTheWorkspaceRequest() throws {
        let result = try parse("omniwm://command/focus-workspace?name=2")

        XCTAssertEqual(
            try result.get(),
            IPCRequest(id: "test", workspace: .focusName(target: WorkspaceTarget(resolvingInput: "2")))
        )
    }

    func testDisplayNamesSurvivePercentEncoding() throws {
        let result = try parse("omniwm://command/focus-workspace?name=Deep%20Work")

        XCTAssertEqual(
            try result.get(),
            IPCRequest(id: "test", workspace: .focusName(target: WorkspaceTarget(resolvingInput: "Deep Work")))
        )
    }

    func testHostIsCaseInsensitive() throws {
        XCTAssertEqual(try parse("omniwm://COMMAND/focus/left").get(), try command(["focus", "left"]))
    }

    func testOtherSchemesAndTargetsAreRefused() throws {
        XCTAssertEqual(try parse("thaw://command/focus/left"), .failure(.wrongScheme))
        XCTAssertEqual(try parse("omniwm://query/workspaces"), .failure(.unsupportedTarget("query")))
        XCTAssertEqual(try parse("omniwm://shell/run"), .failure(.unsupportedTarget("shell")))
    }

    func testUnknownCommandsAndBadArgumentsAreRefused() throws {
        XCTAssertEqual(try parse("omniwm://command/not-a-command"), .failure(.unknownCommand))
        XCTAssertEqual(try parse("omniwm://command/focus/sideways"), .failure(.unknownCommand))
        XCTAssertEqual(try parse("omniwm://command/switch-workspace/0"), .failure(.unknownCommand))
    }

    func testShellAppCommandsAreDeniedOverURLs() throws {
        XCTAssertEqual(
            try parse("omniwm://command/app-open/com.apple.finder"),
            .failure(.deniedCommand("app-open"))
        )
        XCTAssertEqual(
            try parse("omniwm://command/app-new-window/com.apple.finder"),
            .failure(.deniedCommand("app-new-window"))
        )
    }

    func testDestructiveAndStateCommandsAreDeniedOverURLs() throws {
        XCTAssertEqual(
            try parse("omniwm://command/close-focused-window"),
            .failure(.deniedCommand("close-focused-window"))
        )
        for word in IPCWindowStateCommand.allCases.map(\.rawValue) {
            guard case .failure(.deniedCommand) = try parse("omniwm://command/\(word)") else {
                XCTFail("Expected \(word) to be denied")
                continue
            }
        }
    }

    func testWorkspaceMoveCommandsAreDeniedOverURLs() throws {
        for command in IPCWorkspaceCommandName.allCases {
            let permitted = OmniWMURLRouter.isURLPermitted(.workspace(command))
            if command.rawValue.hasPrefix("move-") || command.rawValue.hasPrefix("reorder-") {
                XCTAssertFalse(
                    permitted,
                    "\(command.rawValue) changes window or workspace state and must stay socket-only"
                )
            } else {
                XCTAssertTrue(permitted, "\(command.rawValue) only changes the view")
            }
        }
        XCTAssertEqual(
            try parse("omniwm://command/move-to-workspace/3"),
            .failure(.deniedCommand("move-to-workspace"))
        )
        XCTAssertEqual(
            OmniWMURLRouter.urlWorkspaceCommands,
            Set(IPCWorkspaceCommandName.allCases.filter { $0.rawValue.hasPrefix("switch-workspace") })
        )
    }

    func testNavigationCommandsStayReachableOverURLs() throws {
        XCTAssertTrue(OmniWMURLRouter.isURLPermitted(.openMenuAnywhere))
        XCTAssertNoThrow(try parse("omniwm://command/focus/left").get())
        XCTAssertNoThrow(try parse("omniwm://command/switch-workspace/3").get())
    }

    func testOversizedURLsAreRefusedBeforeParsing() throws {
        let long = "omniwm://command/focus?x=" + String(repeating: "a", count: OmniWMURLRouter.maxURLBytes)

        XCTAssertEqual(try parse(long), .failure(.tooLong))
    }

    func testMalformedURLsFailWithoutProducingARequest() throws {
        let malformed = [
            "omniwm://",
            "omniwm://command",
            "omniwm://command/",
            "omniwm://command//",
            "omniwm://command/focus?x=",
            "omniwm://command/focus/left?x=",
            "omniwm://user:secret@command/focus/left",
            "omniwm://command:99/focus/left",
            "omniwm://command/focus/left#fragment",
            "omniwm://command/focus%0Aleft",
            "omniwm://command/focus%00",
            "omniwm://command/focus-workspace",
            "omniwm://command/focus-workspace?name=",
            "omniwm://command/focus-workspace?other=2",
            "omniwm://command/focus-workspace/2",
            "omniwm://command/" + Array(repeating: "focus", count: OmniWMURLRouter.maxWords + 1).joined(separator: "/"),
            "omniwm://command/focus/" + String(repeating: "a", count: OmniWMURLRouter.maxWordBytes + 1)
        ]

        for text in malformed {
            guard let url = URL(string: text) else { continue }
            if case .success = OmniWMURLRouter.request(for: url) {
                XCTFail("Expected a failure for \(text)")
            }
        }
    }

    // MARK: Handler routing with a fake bridge

    private final class Recorder {
        var sent: [IPCRequest] = []
        var failures: [OmniWMURLError] = []
    }

    private func handler(_ recorder: Recorder, response: IPCResponse?) -> OmniWMURLHandler {
        OmniWMURLHandler(
            send: { request in
                recorder.sent.append(request)
                return response
            },
            reportFailure: { error, _ in recorder.failures.append(error) }
        )
    }

    func testAValidURLIsSentToTheBridgeOnce() async throws {
        let recorder = Recorder()
        let ok = IPCResponse.success(id: "x", kind: .command, status: .executed)

        await handler(recorder, response: ok).handle(try XCTUnwrap(URL(string: "omniwm://command/focus/left")))

        XCTAssertEqual(recorder.sent.count, 1)
        XCTAssertTrue(recorder.failures.isEmpty)
    }

    func testARefusedURLNeverReachesTheBridge() async throws {
        let recorder = Recorder()

        await handler(recorder, response: nil).handle(try XCTUnwrap(URL(string: "omniwm://command/not-a-command")))

        XCTAssertTrue(recorder.sent.isEmpty)
        XCTAssertEqual(recorder.failures, [.unknownCommand])
    }

    func testMissingBridgeIsReported() async throws {
        let recorder = Recorder()

        await handler(recorder, response: nil).handle(try XCTUnwrap(URL(string: "omniwm://command/focus/left")))

        XCTAssertEqual(recorder.failures, [.bridgeUnavailable])
    }

    func testFailedCommandIsReportedButNoChangeIsNot() async throws {
        let url = try XCTUnwrap(URL(string: "omniwm://command/focus/left"))
        let failedRecorder = Recorder()
        let failed = IPCResponse.failure(id: "x", kind: .command, code: .notFound)
        await handler(failedRecorder, response: failed).handle(url)
        XCTAssertEqual(failedRecorder.failures, [.rejected("not_found")])

        let ignoredRecorder = Recorder()
        let ignored = IPCResponse.failure(id: "x", kind: .command, status: .ignored, code: .noChange)
        await handler(ignoredRecorder, response: ignored).handle(url)
        XCTAssertTrue(ignoredRecorder.failures.isEmpty)
    }
}
