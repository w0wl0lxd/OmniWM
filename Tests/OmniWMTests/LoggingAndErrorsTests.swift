// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
@testable import OmniWMCtl
import OmniWMIPC
import ServiceManagement
import XCTest

@MainActor
final class LoggingAndErrorsTests: XCTestCase {
    private struct StubLoginItemError: LocalizedError {
        var errorDescription: String? {
            "approval required"
        }
    }

    private final class FailingLoginItemService: LoginItemService {
        var status: SMAppService.Status = .notRegistered

        func readStatus() -> SMAppService.Status {
            status
        }

        func register() throws {
            throw StubLoginItemError()
        }

        func unregister() throws {
            throw StubLoginItemError()
        }
    }

    override func tearDown() {
        LogErrorTap.shared.reset()
        super.tearDown()
    }

    func testLogChannelSubsystemMatchesBundleIdentifierOrFallback() {
        let expected = Bundle.main.bundleIdentifier ?? "com.barut.OmniWM"
        XCTAssertEqual(LogChannel.subsystem, expected)
    }

    func testNewLogChannelsCaptureErrorsInLogErrorTap() {
        LogErrorTap.shared.reset()

        Log.thaw.error("thaw-probe-error")
        Log.clipboard.error("clipboard-probe-error")
        Log.lifecycle.error("lifecycle-probe-error")
        Log.ipc.errorPrivate("ipc-private-error", detail: "secret-path-detail")
        Log.thaw.noticePrivate("thaw-private", detail: "secret-detail")
        Log.clipboard.debugPrivate("clipboard-private", detail: "secret-payload")

        let dump = LogErrorTap.shared.dump()
        XCTAssertTrue(dump.contains("[error] thaw: thaw-probe-error"))
        XCTAssertTrue(dump.contains("[error] clipboard: clipboard-probe-error"))
        XCTAssertTrue(dump.contains("[error] lifecycle: lifecycle-probe-error"))
        XCTAssertTrue(dump.contains("[error] ipc: ipc-private-error"))
        XCTAssertFalse(dump.contains("secret-path-detail"))
        XCTAssertFalse(dump.contains("secret-detail"))
        XCTAssertFalse(dump.contains("secret-payload"))
    }

    func testTypedErrorsExposeActionableLocalizedDescriptions() {
        let cases: [(any Error, String)] = [
            (NativeMenuBarPreferencesError.unavailable, "trackedApplications"),
            (NativeMenuBarPreferencesError.unsupportedFormat, "unsupported format"),
            (NativeMenuBarPreferencesError.writeFailed, "Control Center"),
            (ConfigScriptStoreError.corrupt, "omniwm.store.clear()"),
            (ConfigScriptStoreError.tooLarge, "KiB"),
            (ConfigScriptStoreError.unreadable("disk offline"), "disk offline"),
            (ConfigScriptStoreError.unwritable("read-only"), "read-only"),
            (
                ShellStoreFailure(
                    namespace: ShellStoreNamespace(profile: "default", package: "clock", instance: nil),
                    message: "quota exceeded"
                ),
                "clock"
            ),
            (ShellResourceFailure("clipboard_denied"), "clipboard_denied"),
            (ShellHTTPFailure("http_timeout"), "http_timeout"),
            (AXWindowEnumerationError.applicationUnavailable(.cannotComplete), "AXError"),
            (AXWindowEnumerationError.contextUnavailable, "thread"),
            (AXWindowEnumerationError.invalidApplicationWindows, "AXWindows"),
            (AXWindowEnumerationError.subscriptionFailed, "subscribe"),
            (AXWindowEnumerationError.timedOut, "Timed out"),
            (RunLoopTimeoutError(timeout: .seconds(2)), "timed out"),
            (MenuExtractionError.ax(.apiDisabled), "AXError"),
            (MenuExtractionError.invalidResponse, "unexpected attribute"),
            (MenuExtractionError.deadlineExceeded, "deadline"),
            (LaunchProcessScanError.inventoryUnavailable, "process list"),
            (LaunchProcessScanError.inventoryIncomplete, "completely"),
            (LaunchProcessScanError.processIdentityUnavailable(4242), "4242"),
            (WorkspaceTargetResolutionError.invalidTarget, "invalid"),
            (WorkspaceTargetResolutionError.ambiguousDisplayName, "more than one"),
            (WorkspaceTargetResolutionError.notFound, "not found")
        ]

        for (error, expectedSubstring) in cases {
            let localized = error as? LocalizedError
            XCTAssertNotNil(localized, "\(error) must conform to LocalizedError")
            let description = localized?.errorDescription ?? ""
            XCTAssertFalse(description.isEmpty, "\(error) must provide a non-empty errorDescription")
            XCTAssertTrue(
                description.contains(expectedSubstring),
                "Expected '\(description)' to contain '\(expectedSubstring)'"
            )
        }
    }

    func testClipboardPersistenceLogsCorruptHistoryWithoutLeakingPayload() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMClipboardLogTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configuration = ClipboardHistoryConfiguration(
            isEnabled: true, maxItems: 10, maxItemBytes: 4096, maxTotalBytes: 40960, storageDirectory: directory
        )
        let fileURL = configuration.storageURL
        try Data("not-valid-json-secret-token".utf8).write(to: fileURL)

        LogErrorTap.shared.reset()
        let loaded = await ClipboardHistoryStore(configuration: configuration).load()

        XCTAssertTrue(loaded.isEmpty)
        let dump = LogErrorTap.shared.dump()
        XCTAssertTrue(dump.contains("[error] clipboard: Failed to load clipboard history"))
        XCTAssertFalse(dump.contains(fileURL.path))
        XCTAssertFalse(dump.contains("secret-token"))
    }

    func testLoginItemFailureRecordsLifecycleError() async {
        LogErrorTap.shared.reset()
        let manager = LoginItemManager(service: FailingLoginItemService())

        await manager.setEnabled(true)

        XCTAssertEqual(manager.lastErrorDescription, "approval required")
        let dump = LogErrorTap.shared.dump()
        XCTAssertTrue(dump.contains("[error] lifecycle: Failed to register login item: approval required"))
    }

    func testNativeMenuBarHiderLogsFailureThroughUnifiedLogChannel() {
        LogErrorTap.shared.reset()
        let journalURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMHiderLogTest-\(UUID().uuidString).json")
        let hider = NativeMenuBarHider(
            preferences: NativeMenuBarPreferences(
                read: { throw NativeMenuBarPreferencesError.unavailable },
                write: { _ in }
            ),
            journalURL: journalURL
        )

        let applied = hider.apply(configuredBundleIDs: ["com.example.app"], hiddenBundleIDs: ["com.example.app"])

        XCTAssertFalse(applied)
        let dump = LogErrorTap.shared.dump()
        XCTAssertTrue(dump.contains("[error] HiddenBar: Native menu bar visibility update failed:"))
        XCTAssertTrue(dump.contains("trackedApplications"))
    }

    func testAssetCatalogProcessRunnerLogsMissingExecutableFailure() async {
        LogErrorTap.shared.reset()
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMMissingAssetTool-\(UUID().uuidString)")

        let data = await WorkspaceBarAssetCatalogProcessRunner.run(
            executableURL: missing,
            arguments: [],
            timeout: .seconds(1)
        )

        XCTAssertNil(data)
        let dump = LogErrorTap.shared.dump()
        XCTAssertTrue(dump.contains("[error] shell: Failed to launch asset catalog tool"))
        XCTAssertTrue(dump.contains(missing.path))
    }

    func testIPCClientErrorsAreTransportErrorsWithContextAndPreserveCLIJSONSchema() throws {
        let missingPath = "/tmp/owm-\(UUID().uuidString.prefix(8)).sock"
        let client = IPCClient(socketPath: missingPath)

        var thrownError: Error?
        do {
            _ = try client.openConnection()
        } catch {
            thrownError = error
        }

        let error = try XCTUnwrap(thrownError)
        XCTAssertTrue(CLIRuntimeOutput.isTransportError(error))
        let message = CLIRenderer.formattedErrorMessage(error)
        XCTAssertTrue(message.contains(missingPath))
        XCTAssertTrue(message.contains("IPC enabled"))

        let jsonOutput = try CLIRenderer.transportErrorOutput(error, format: .json)
        let envelope = try JSONDecoder().decode(CLILocalFailureEnvelope.self, from: jsonOutput.data)
        XCTAssertFalse(envelope.ok)
        XCTAssertEqual(envelope.source, "cli")
        XCTAssertEqual(envelope.status, .error)
        XCTAssertEqual(envelope.code, .transportFailure)
        XCTAssertEqual(envelope.exitCode, CLIExitCode.transportFailure.rawValue)
        XCTAssertTrue(envelope.message.contains(missingPath))
    }
}
