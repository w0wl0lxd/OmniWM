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
        XCTAssertFalse(settings.hiddenBar.enabled)
        do {
            try HiddenBarThawGuard.check(table: "hiddenBar", key: "enabled", value: true, runningBundleIDs: { thaw })
            settings.hiddenBar.enabled = true
        } catch {
            XCTAssertNotNil((error as? LocalizedError)?.errorDescription)
        }
        XCTAssertFalse(settings.hiddenBar.enabled)
    }

    func testResetIsRefusedOnlyForTheHiddenBarTableWhileThawRuns() throws {
        XCTAssertThrowsError(try HiddenBarThawGuard.checkReset(table: "hiddenBar", runningBundleIDs: { thaw }))
        try HiddenBarThawGuard.checkReset(table: "hiddenBar", runningBundleIDs: { others })
        try HiddenBarThawGuard.checkReset(table: "workspaceBar", runningBundleIDs: { XCTFail("read")
            return thaw
        })
    }

    func testBlockedStateFollowsThaw() {
        XCTAssertTrue(HiddenBarThawGuard.blocksEnabled(runningBundleIDs: { thaw }))
        XCTAssertFalse(HiddenBarThawGuard.blocksEnabled(runningBundleIDs: { others }))
    }

    func testTheRefusalTextCarriesTheRecoveryStep() {
        let text = HiddenBarThawConflict().errorDescription ?? ""
        XCTAssertTrue(text.contains("Thaw"))
        XCTAssertTrue(text.contains("Quit Thaw"))
    }

    func testEditEntryPointsRefuseWhileThawRuns() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMThawEntryTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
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
        let controller = WMController(settings: settings)
        let running = thaw
        do {
            try await ShellSettingsEdits.set(
                true,
                key: "enabled",
                table: "hiddenBar",
                settings: settings,
                controller: controller,
                runningBundleIDs: { running }
            )
            XCTFail("set did not refuse")
        } catch {
            XCTAssertEqual(error as? HiddenBarThawConflict, HiddenBarThawConflict())
        }
        do {
            try await ShellSettingsEdits.reset(
                table: "hiddenBar",
                settings: settings,
                controller: controller,
                runningBundleIDs: { running }
            )
            XCTFail("reset did not refuse")
        } catch {
            XCTAssertEqual(error as? HiddenBarThawConflict, HiddenBarThawConflict())
        }
    }
}
