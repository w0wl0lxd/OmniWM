// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class MenuBarBackgroundTests: XCTestCase {
    @MainActor
    private final class FakeSystem {
        var blurred: Bool?
        private(set) var writes: [Bool] = []
        private(set) var reports: [String] = []

        init(blurred: Bool?) {
            self.blurred = blurred
        }

        var system: MenuBarBackgroundApplier.System {
            .init(
                read: { [self] in blurred },
                write: { [self] in
                    writes.append($0)
                    blurred = $0
                },
                report: { [self] in reports.append($0) }
            )
        }
    }

    private func makeSettings() -> SettingsStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMMenuBarBackgroundTests-\(UUID().uuidString)", isDirectory: true)
        return SettingsStore(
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
    }

    func testSystemModeNeverWritesAndLeavesNoHold() {
        let settings = makeSettings()
        let fake = FakeSystem(blurred: true)
        MenuBarBackgroundApplier(system: fake.system, settings: settings).apply(.system)
        XCTAssertEqual(fake.writes, [])
        XCTAssertNil(settings.menuBarBackgroundHold)
    }

    func testTransparentWritesOnceRemembersTheEarlierValueAndSystemRestoresIt() {
        let settings = makeSettings()
        let fake = FakeSystem(blurred: true)
        let applier = MenuBarBackgroundApplier(system: fake.system, settings: settings)

        applier.apply(.transparent)
        applier.apply(.transparent)
        XCTAssertEqual(fake.writes, [false])
        XCTAssertEqual(settings.menuBarBackgroundHold, MenuBarBackgroundHold(previous: true))

        applier.apply(.blurred)
        XCTAssertEqual(fake.writes, [false, true])
        XCTAssertEqual(settings.menuBarBackgroundHold, MenuBarBackgroundHold(previous: true))

        applier.apply(.transparent)
        applier.apply(.system)
        XCTAssertEqual(fake.writes, [false, true, false, true])
        XCTAssertEqual(fake.blurred, true)
        XCTAssertNil(settings.menuBarBackgroundHold)
    }

    func testMatchingValueWritesNothingButStillRecordsTheHold() {
        let settings = makeSettings()
        let fake = FakeSystem(blurred: false)
        let applier = MenuBarBackgroundApplier(system: fake.system, settings: settings)

        applier.apply(.transparent)
        XCTAssertEqual(fake.writes, [])
        XCTAssertEqual(settings.menuBarBackgroundHold, MenuBarBackgroundHold(previous: false))
        applier.apply(.system)
        XCTAssertEqual(fake.writes, [])
        XCTAssertNil(settings.menuBarBackgroundHold)
    }

    func testMissingSymbolMakesEveryModeANoOp() {
        let settings = makeSettings()
        let fake = FakeSystem(blurred: nil)
        let applier = MenuBarBackgroundApplier(system: fake.system, settings: settings)
        for mode in MenuBarBackground.allCases {
            applier.apply(mode)
        }
        XCTAssertEqual(fake.writes, [])
        XCTAssertNil(settings.menuBarBackgroundHold)
        XCTAssertFalse(fake.system.isAvailable)
        XCTAssertEqual(fake.reports.count, 2)
    }

    func testAvailableSymbolReportsNothing() {
        let settings = makeSettings()
        let fake = FakeSystem(blurred: true)
        let applier = MenuBarBackgroundApplier(system: fake.system, settings: settings)
        applier.apply(.transparent)
        applier.apply(.system)
        XCTAssertTrue(fake.system.isAvailable)
        XCTAssertEqual(fake.reports, [])
    }

    func testBackgroundDefaultsToSystemForExistingFilesAndRoundTrips() throws {
        let source = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        XCTAssertTrue(source.contains("menuBarBackground = \"system\""))
        let omitted = source.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("menuBarBackground") }
            .joined(separator: "\n")
        let decoded = try SettingsTOMLCodec.decode(Data(omitted.utf8))
        let settings = StatusBarSettings()
        settings.menuBarBackground = .blurred
        settings.apply(decoded.statusBar)
        XCTAssertEqual(settings.menuBarBackground, .system)

        for mode in MenuBarBackground.allCases {
            settings.menuBarBackground = mode
            var export = SettingsExport.defaults()
            export.statusBar = settings.export()
            let data = try SettingsTOMLCodec.encode(export)
            XCTAssertEqual(try SettingsTOMLCodec.decode(data).statusBar.menuBarBackground, mode)
        }
    }
}
