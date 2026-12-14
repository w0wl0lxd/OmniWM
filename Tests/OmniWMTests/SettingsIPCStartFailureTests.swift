// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class SettingsIPCStartFailureTests: XCTestCase {
    private struct StartFailure: Error {}

    func testIPCStartFailureIsRuntimeOnlyAndDoesNotRewriteLiteralSetting() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsIPCStartFailureTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let storage = SettingsFilePersistence(directory: root, startWatching: false, deferSaves: false)
        let source = "return { general = { ipcEnabled = true }, gaps = { size = 5 } }"
        try Data(source.utf8).write(to: storage.fileURL)
        let settings = SettingsStore(
            persistence: storage,
            runtimeState: RuntimeStateStore(directory: root.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: true
        )
        var ipcChanges: [Bool] = []
        settings.onIPCEnabledChanged = { ipcChanges.append($0) }

        XCTAssertTrue(settings.ipcEnabled)
        XCTAssertFalse(settings.ipcStartFailed)

        let failure = settings.attemptIPCStart { throw StartFailure() }
        XCTAssertTrue(failure is StartFailure)
        XCTAssertTrue(settings.ipcStartFailed)
        XCTAssertTrue(settings.ipcEnabled)
        XCTAssertTrue(ipcChanges.isEmpty)

        settings.gaps.size = 6
        settings.flushNow()

        let reloaded = SettingsFilePersistence(directory: root, startWatching: false, deferSaves: false).loadOutcome()
        XCTAssertNil(reloaded.notice)
        XCTAssertEqual(reloaded.export?.ipcEnabled, true)
        XCTAssertEqual(reloaded.export?.gaps.size, 6)

        XCTAssertNil(settings.attemptIPCStart {})
        XCTAssertFalse(settings.ipcStartFailed)
        XCTAssertTrue(settings.ipcEnabled)
    }
}
