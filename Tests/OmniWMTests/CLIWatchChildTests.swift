// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWMCtl
import OmniWMIPC
import XCTest

final class CLIWatchChildTests: XCTestCase {
    func testExecutablePathSkipsDirectories() throws {
        let fileManager = FileManager.default
        let directoryURL = fileManager.temporaryDirectory
            .appendingPathComponent("OmniWMWatchPath-\(UUID().uuidString)", isDirectory: true)
        let firstDirectoryURL = directoryURL.appendingPathComponent("first", isDirectory: true)
        let secondDirectoryURL = directoryURL.appendingPathComponent("second", isDirectory: true)
        let executableName = "hook"
        let executableURL = secondDirectoryURL.appendingPathComponent(executableName)
        try fileManager.createDirectory(
            at: firstDirectoryURL.appendingPathComponent(executableName, isDirectory: true),
            withIntermediateDirectories: true
        )
        try fileManager.createDirectory(at: secondDirectoryURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directoryURL) }
        try "#!/bin/sh\nexit 0\n".write(to: executableURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)

        XCTAssertEqual(
            try CLIWatchChild.resolveExecutablePath(
                named: executableName,
                environment: ["PATH": "\(firstDirectoryURL.path):\(secondDirectoryURL.path)"]
            ),
            executableURL.path
        )
    }

    func testExecutablePathPreservesEmptyEntriesAndSearchOrder() throws {
        let fileManager = FileManager.default
        let executableName = "omniwm-watch-path-\(UUID().uuidString)"
        let currentExecutableURL = URL(fileURLWithPath: fileManager.currentDirectoryPath)
            .appendingPathComponent(executableName)
        let directoryURL = fileManager.temporaryDirectory
            .appendingPathComponent("OmniWMWatchPath-\(UUID().uuidString)", isDirectory: true)
        let pathExecutableURL = directoryURL.appendingPathComponent(executableName)
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: currentExecutableURL)
            try? fileManager.removeItem(at: directoryURL)
        }
        for url in [currentExecutableURL, pathExecutableURL] {
            try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }

        let missingDirectoryPath = directoryURL.appendingPathComponent("missing", isDirectory: true).path
        for (path, expected) in [
            ("", currentExecutableURL.path),
            (":\(directoryURL.path)", currentExecutableURL.path),
            ("\(missingDirectoryPath)::\(directoryURL.path)", currentExecutableURL.path),
            ("\(missingDirectoryPath):", currentExecutableURL.path),
            ("\(directoryURL.path):", pathExecutableURL.path),
            (directoryURL.path, pathExecutableURL.path)
        ] {
            XCTAssertEqual(
                try CLIWatchChild.resolveExecutablePath(named: executableName, environment: ["PATH": path]),
                expected,
                path
            )
        }
        XCTAssertThrowsError(
            try CLIWatchChild.resolveExecutablePath(named: executableName, environment: ["PATH": missingDirectoryPath])
        ) { error in
            XCTAssertEqual((error as? POSIXError)?.code, .ENOENT)
        }
    }

    func testWatchChildIgnoresBrokenPipeWhenChildExitsBeforeReadingStdin() async throws {
        let event = IPCEventEnvelope.success(
            id: "event-epipe",
            channel: .displayChanged,
            result: IPCResult(displays: IPCDisplaysQueryResult(displays: []))
        )
        let state = CLIWatchProcessState()

        let result = try await CLIWatchChild.run(
            event: event,
            childArguments: ["/usr/bin/true"],
            processState: state
        )

        XCTAssertEqual(result.terminationReason, .exit)
        XCTAssertEqual(result.terminationStatus, 0)
    }

    func testWatchChildDoesNotDeadlockOnLargePayloadWhenChildIgnoresStdin() async throws {
        let largeTitle = String(repeating: "a", count: 128 * 1024)
        let event = IPCEventEnvelope.success(
            id: "event-large-epipe",
            channel: .windowsChanged,
            result: IPCResult(
                windows: IPCWindowsQueryResult(
                    windows: [IPCWindowQuerySnapshot(id: "ow_large", title: largeTitle)]
                )
            )
        )
        let state = CLIWatchProcessState()

        let result = try await CLIWatchChild.run(
            event: event,
            childArguments: ["/bin/sleep", "0.05"],
            processState: state
        )

        XCTAssertEqual(result.terminationReason, .exit)
        XCTAssertEqual(result.terminationStatus, 0)
    }

    func testWatchProcessStateTerminatesProcessRegisteredAfterTerminateSignal() throws {
        let state = CLIWatchProcessState()
        XCTAssertFalse(state.isTerminated)
        state.terminateCurrent()
        XCTAssertTrue(state.isTerminated)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
            }
            process.waitUntilExit()
        }

        state.set(process)
        process.waitUntilExit()
        XCTAssertFalse(process.isRunning)
    }
}
