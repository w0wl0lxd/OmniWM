// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class ConfigIPCContractTests: XCTestCase {
    private enum TestFailure: Error {
        case missingConfigResult
    }

    func testRequestAndResultTravelAsTheConfigKind() throws {
        for request in [
            IPCConfigRequest(name: .status),
            IPCConfigRequest(name: .reload),
            IPCConfigRequest(name: .validate, file: "/tmp/settings.toml")
        ] {
            let line = try IPCWire.encodeRequestLine(IPCRequest(id: "config", config: request))
            let json = String(decoding: line, as: UTF8.self)
            XCTAssertTrue(json.contains(#""kind":"config""#), json)
            XCTAssertEqual(try IPCWire.decodeRequest(from: line), IPCRequest(id: "config", config: request))
        }
        let validate = try IPCWire.encodeRequestLine(
            IPCRequest(id: "config", config: IPCConfigRequest(name: .validate, file: "/tmp/s.toml"))
        )
        XCTAssertTrue(String(decoding: validate, as: UTF8.self)
            .contains(#""payload":{"file":"\/tmp\/s.toml","name":"validate"}"#))

        let version = OmniWMIPCProtocol.version
        for payload in [#"{}"#, #"{"name":"explode"}"#, #"{"file":"/tmp/s.toml"}"#] {
            let line = Data(#"{"version":\#(version),"id":"config","kind":"config","payload":\#(payload)}"#.utf8)
            XCTAssertThrowsError(try IPCWire.decodeRequest(from: line), payload)
        }

        XCTAssertEqual(IPCRequestKind.config.rawValue, "config")
        XCTAssertEqual(IPCResponseKind(requestKind: .config), .config)
        XCTAssertEqual(IPCResultKind.config.rawValue, "config")
        XCTAssertEqual(IPCErrorCode.configInvalid.rawValue, "config_invalid")

        let result = IPCConfigResult(
            action: .validate,
            outcome: .rejected,
            filePath: "/tmp/s.toml",
            schemaVersion: 5,
            reason: "bad",
            unknownKeys: [IPCConfigUnknownKey(path: "a.b", suggestion: "a.bc"), IPCConfigUnknownKey(path: "z")],
            clampedValues: [IPCConfigClampedValue(key: "k", value: "1", applied: "2")],
            issues: [IPCConfigIssue(id: "i", severity: "warning", message: "m")]
        )
        let response = IPCResponse.failure(
            id: "config",
            kind: .config,
            code: .configInvalid,
            result: IPCResult(config: result)
        )
        let encoded = try IPCWire.encodeResponseLine(response)
        XCTAssertEqual(try IPCWire.decodeResponse(from: encoded), response)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var reference = try encoder.encode(response)
        reference.append(0x0A)
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), String(decoding: reference, as: UTF8.self))
    }

    func testCommandsAndCapabilitiesDiscoverTheConfigDescriptors() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "ConfigIPCContractTests")
        let router = IPCQueryRouter(controller: controller, appVersion: "test", sessionToken: "session")
        let descriptors = IPCAutomationManifest.configActionDescriptors

        XCTAssertEqual(descriptors.count, 3)
        XCTAssertEqual(router.commandsResult().configActions, descriptors)
        XCTAssertEqual(router.capabilitiesResult().configActions, descriptors)
    }

    func testStatusListsATypoKeyWithItsHintAndReportsClampedValues() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let base = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        let typo = base
            .replacingOccurrences(of: "infiniteLoop = ", with: "infinteLoop = false\ninfiniteLoop = ")
            .replacingOccurrences(of: "wheelActionCooldownMs = 150", with: "wheelActionCooldownMs = 5000")
        try Data(typo.utf8).write(to: fixture.settingsURL)

        let response = fixture.execute(IPCConfigRequest(name: .status))

        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.kind, .config)
        let result = try configResult(response)
        XCTAssertEqual(result.action, .status)
        XCTAssertEqual(result.outcome, .ok)
        XCTAssertEqual(result.schemaVersion, 5)
        XCTAssertEqual(result.filePath, fixture.settingsURL.path)
        XCTAssertFalse(result.writesBlocked)
        XCTAssertFalse(result.applied)
        XCTAssertEqual(
            result.unknownKeys,
            [IPCConfigUnknownKey(path: "niri.infinteLoop", suggestion: "niri.infiniteLoop")]
        )
        XCTAssertEqual(result.clampedValues, [
            IPCConfigClampedValue(key: "gestures.wheelActionCooldownMs", value: "5000", applied: "2000")
        ])
        XCTAssertEqual(Set(result.issues.map(\.id)), ["unknown-config-keys", "clamped-config-values"])
        XCTAssertEqual(try Data(contentsOf: fixture.settingsURL), Data(typo.utf8))
    }

    func testReloadOfARejectedFileKeepsTheCurrentSettingsAndAcceptsARepair() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let settings = fixture.controller.settings
        settings.gaps.size = 23

        var rejected = SettingsExport.defaults()
        rejected.gaps.size = 99
        rejected.gestures.scrollEnabled = false
        rejected.gestures.workspaceSwipeEnabled = true
        rejected.gestures.workspaceSwipeFingerCount = .four
        rejected.gestures.workspaceSwipeAxis = .vertical
        rejected.gestures.overviewGestureEnabled = true
        rejected.gestures.overviewGestureFingerCount = .four
        let rejectedData = try SettingsTOMLCodec.encode(rejected)
        try rejectedData.write(to: fixture.settingsURL)

        let failed = fixture.execute(IPCConfigRequest(name: .reload))

        XCTAssertFalse(failed.ok)
        XCTAssertEqual(failed.code, .configInvalid)
        XCTAssertEqual(failed.kind, .config)
        let failedResult = try configResult(failed)
        XCTAssertEqual(failedResult.outcome, .rejected)
        XCTAssertFalse(failedResult.applied)
        XCTAssertFalse(failedResult.reason?.isEmpty ?? true)
        XCTAssertEqual(settings.gaps.size, 23)
        XCTAssertEqual(try Data(contentsOf: fixture.settingsURL), rejectedData)
        let status = try configResult(fixture.execute(IPCConfigRequest(name: .status)))
        XCTAssertEqual(status.outcome, .rejected)
        XCTAssertEqual(status.reason, failedResult.reason)

        var repaired = SettingsExport.defaults()
        repaired.gaps.size = 31
        try SettingsTOMLCodec.encode(repaired).write(to: fixture.settingsURL)

        let applied = fixture.execute(IPCConfigRequest(name: .reload))

        XCTAssertTrue(applied.ok)
        XCTAssertEqual(applied.status, .executed)
        let appliedResult = try configResult(applied)
        XCTAssertEqual(appliedResult.outcome, .ok)
        XCTAssertTrue(appliedResult.applied)
        XCTAssertEqual(settings.gaps.size, 31)
    }

    func testReloadReadsAnUnchangedFileThatTheChangeCheckSkipped() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let settings = fixture.controller.settings
        var edited = SettingsExport.defaults()
        edited.gaps.size = 41
        try SettingsTOMLCodec.encode(edited).write(to: fixture.settingsURL)

        fixture.controller.settings.reloadSettingsFromDisk()
        XCTAssertEqual(settings.gaps.size, 41)
        settings.gaps.size = 5

        let response = fixture.execute(IPCConfigRequest(name: .reload))

        XCTAssertTrue(response.ok)
        XCTAssertEqual(settings.gaps.size, 41)
    }

    func testValidateDecodesAFileWithoutApplyingIt() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let settings = fixture.controller.settings
        settings.gaps.size = 23
        var candidate = SettingsExport.defaults()
        candidate.gaps.size = 77
        let candidatePath = fixture.root.appendingPathComponent("candidate.toml")
        try SettingsTOMLCodec.encode(candidate).write(to: candidatePath)

        let valid = fixture.execute(IPCConfigRequest(name: .validate, file: candidatePath.path))

        XCTAssertTrue(valid.ok)
        let validResult = try configResult(valid)
        XCTAssertEqual(validResult.action, .validate)
        XCTAssertEqual(validResult.outcome, .ok)
        XCTAssertEqual(validResult.filePath, candidatePath.path)
        XCTAssertFalse(validResult.applied)
        XCTAssertEqual(settings.gaps.size, 23)

        let broken = fixture.root.appendingPathComponent("broken.toml")
        try Data("this is = not [valid".utf8).write(to: broken)
        let invalid = fixture.execute(IPCConfigRequest(name: .validate, file: broken.path))
        XCTAssertFalse(invalid.ok)
        XCTAssertEqual(invalid.code, .configInvalid)
        let invalidResult = try configResult(invalid)
        XCTAssertEqual(invalidResult.outcome, .rejected)
        XCTAssertFalse(invalidResult.reason?.isEmpty ?? true)

        let future = fixture.root.appendingPathComponent("future.toml")
        try Data("schemaVersion = 99\n".utf8).write(to: future)
        let unsupported = try configResult(fixture.execute(IPCConfigRequest(name: .validate, file: future.path)))
        XCTAssertEqual(unsupported.outcome, .blocked)
        XCTAssertEqual(unsupported.schemaVersion, 99)

        let defaultTarget = fixture.execute(IPCConfigRequest(name: .validate))
        XCTAssertTrue(defaultTarget.ok)
        XCTAssertEqual(try configResult(defaultTarget).filePath, fixture.settingsURL.path)
        XCTAssertEqual(settings.gaps.size, 23)
    }

    func testValidateRefusesRelativeMissingAndMisplacedArguments() throws {
        let fixture = Fixture()
        defer { fixture.remove() }

        let relative = fixture.execute(IPCConfigRequest(name: .validate, file: "settings.toml"))
        XCTAssertEqual(relative.code, .invalidArguments)
        XCTAssertNil(relative.result)

        let misplaced = fixture.execute(IPCConfigRequest(name: .status, file: "/tmp/settings.toml"))
        XCTAssertEqual(misplaced.code, .invalidArguments)

        let missing = fixture.execute(IPCConfigRequest(
            name: .validate,
            file: fixture.root.appendingPathComponent("none.toml").path
        ))
        XCTAssertEqual(missing.code, .notFound)
        XCTAssertEqual(try configResult(missing).outcome, .unreadable)

        let directory = fixture.execute(IPCConfigRequest(name: .validate, file: fixture.root.path))
        XCTAssertEqual(directory.code, .notFound)
        XCTAssertEqual(try configResult(directory).outcome, .unreadable)
    }

    func testValidateRefusesAFileOverTheSizeLimit() throws {
        let fixture = Fixture()
        defer { fixture.remove() }
        let large = fixture.root.appendingPathComponent("large.toml")
        try Data(repeating: 0x23, count: IPCConfigRequestExecutor.maximumFileBytes + 1).write(to: large)

        let response = fixture.execute(IPCConfigRequest(name: .validate, file: large.path))

        XCTAssertEqual(response.code, .notFound)
        XCTAssertEqual(try configResult(response).outcome, .unreadable)
    }

    func testBridgeRoutesConfigRequests() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "ConfigIPCContractTests")
        let bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: "0.0.0-test",
            sessionToken: "session",
            authorizationToken: "token"
        )
        addTeardownBlock { await bridge.shutdown() }

        let response = await bridge.localResponse(for: IPCRequest(
            id: "config",
            config: IPCConfigRequest(name: .status)
        ))

        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.kind, .config)
        XCTAssertEqual(try configResult(response).action, .status)
    }

    @MainActor
    private struct Fixture {
        let root: URL
        let controller: WMController

        var settingsURL: URL {
            controller.settings.settingsFileURL
        }

        init() {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ConfigIPCContractTests-\(UUID().uuidString)", isDirectory: true)
            let settings = SettingsStore(
                persistence: SettingsFilePersistence(
                    directory: root.appendingPathComponent("config", isDirectory: true),
                    startWatching: false,
                    deferSaves: false
                ),
                runtimeState: RuntimeStateStore(
                    directory: root.appendingPathComponent("state", isDirectory: true),
                    deferSaves: false
                ),
                autosaveEnabled: false
            )
            controller = WMController(settings: settings)
        }

        func execute(_ request: IPCConfigRequest) -> IPCResponse {
            IPCConfigRequestExecutor(controller: controller).response(for: request, id: "config")
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func configResult(_ response: IPCResponse) throws -> IPCConfigResult {
        guard case let .config(result)? = response.result?.payload else {
            XCTFail("response \(response.code?.rawValue ?? "ok") carried no config result")
            throw TestFailure.missingConfigResult
        }
        return result
    }
}
