// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class HiddenBarThawGuardTests: XCTestCase {
    private let thaw: Set<String> = [HiddenBarThawGuard.thawBundleID, "com.apple.finder"]
    private let others: Set<String> = ["com.apple.finder", "com.stonerl.Thaw.helper"]

    func testEnablingIsRefusedWhileThawRuns() {
        XCTAssertThrowsError(
            try HiddenBarThawGuard.check(table: "hiddenBar", key: "enabled", value: true, runningBundleIDs: { thaw })
        ) { error in
            XCTAssertEqual(error as? HiddenBarThawConflict, HiddenBarThawConflict())
        }
    }

    func testEnablingPassesWhenThawIsNotRunning() throws {
        try HiddenBarThawGuard.check(table: "hiddenBar", key: "enabled", value: true, runningBundleIDs: { others })
        try HiddenBarThawGuard.check(table: "hiddenBar", key: "enabled", value: true, runningBundleIDs: { [] })
    }

    func testOtherEditsAndDisablingNeverReadTheRunningApps() throws {
        let unreachable: () -> Set<String> = {
            XCTFail("The guard read the running apps for an edit it does not cover")
            return []
        }
        try HiddenBarThawGuard.check(table: "hiddenBar", key: "enabled", value: false, runningBundleIDs: unreachable)
        try HiddenBarThawGuard.check(
            table: "hiddenBar",
            key: "rehideIntervalSeconds",
            value: 8,
            runningBundleIDs: unreachable
        )
        try HiddenBarThawGuard.check(table: "workspaceBar", key: "enabled", value: true, runningBundleIDs: unreachable)
    }

    func testRefusalLeavesTheStoredSettingOff() {
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("OmniWMThawGuardTests-\(UUID().uuidString)", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("OmniWMThawGuardState-\(UUID().uuidString)", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        settings.hiddenBar.enabled = false
        XCTAssertFalse(settings.hiddenBar.enabled)
        do {
            try HiddenBarThawGuard.check(table: "hiddenBar", key: "enabled", value: true, runningBundleIDs: { thaw })
            settings.hiddenBar.enabled = true
        } catch {
            XCTAssertNotNil((error as? LocalizedError)?.errorDescription)
        }
        XCTAssertFalse(settings.hiddenBar.enabled)
    }
}
