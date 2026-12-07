// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceBarChromeKeysTests: XCTestCase {
    private nonisolated(unsafe) var root: URL!

    private let monitor = Monitor(
        id: .init(displayId: 7),
        displayId: 7,
        frame: CGRect(x: 0, y: 0, width: 800, height: 600),
        visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
        hasNotch: false,
        name: "Side"
    )

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testDefaultsKeepTheCurrentChromeAndBehaviour() {
        let resolved = WorkspaceBarSettings().resolved(for: monitor)
        XCTAssertEqual(resolved.cornerRadius, -1)
        XCTAssertEqual(resolved.outlineWidth, 0)
        XCTAssertEqual(resolved.outlineOpacity, 0.3)
        XCTAssertEqual(resolved.widgetSpacing, -1)
        XCTAssertEqual(resolved.fontScale, 1)
        XCTAssertFalse(resolved.revealOnWorkspaceSwitch)
        XCTAssertFalse(resolved.hideOnOverview)
        XCTAssertEqual(resolved.rightClickCommand, "")
        XCTAssertEqual(resolved.middleClickCommand, "")
        let style = ShellBarStyle()
        XCTAssertEqual(style.radius, -1)
        XCTAssertEqual(style.outline, 0)
        XCTAssertEqual(style.spacing, -1)
        XCTAssertEqual(style.fontScale, 1)
        XCTAssertEqual(style.rightClick, "")
        XCTAssertEqual(style.middleClick, "")
    }

    func testShellTomlSetsChromeKeysGloballyAndClampsThem() throws {
        try write("""
        [profiles.default.workspaceBar]
        cornerRadius = 12
        outlineWidth = 99
        outlineOpacity = 0.6
        widgetSpacing = 3
        fontScale = 0.1
        revealOnWorkspaceSwitch = true
        hideOnOverview = true
        """)
        var problems: [String] = []
        let override = try XCTUnwrap(ShellConfig.load(shellDirectory: root, problems: &problems)?.barOverride)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(override.settings.cornerRadius, 12)
        XCTAssertEqual(override.settings.outlineWidth, 8)
        XCTAssertEqual(override.settings.outlineOpacity, 0.6)
        XCTAssertEqual(override.settings.widgetSpacing, 3)
        XCTAssertEqual(override.settings.fontScale, 0.5)
        XCTAssertEqual(override.settings.revealOnWorkspaceSwitch, true)
        XCTAssertEqual(override.settings.hideOnOverview, true)
        for key in [
            "cornerRadius", "outlineWidth", "outlineOpacity", "widgetSpacing", "fontScale",
            "revealOnWorkspaceSwitch", "hideOnOverview"
        ] {
            XCTAssertTrue(override.overriddenKeys.contains(key), key)
        }

        let settings = WorkspaceBarSettings()
        settings.profileOverride = override
        let resolved = settings.resolved(for: monitor)
        XCTAssertEqual(resolved.cornerRadius, 12)
        XCTAssertEqual(resolved.outlineWidth, 8)
        XCTAssertEqual(resolved.outlineOpacity, 0.6)
        XCTAssertEqual(resolved.widgetSpacing, 3)
        XCTAssertEqual(resolved.fontScale, 0.5)
        XCTAssertTrue(resolved.revealOnWorkspaceSwitch)
        XCTAssertTrue(resolved.hideOnOverview)
    }

    func testPerDisplayOverridesWinOverTheGlobalKeysAndClampAtResolve() throws {
        try write("""
        [profiles.default.workspaceBar]
        cornerRadius = 12
        fontScale = 1.2
        """)
        var override = try XCTUnwrap(ShellConfig.load(shellDirectory: root)?.barOverride)
        override.monitorOverrides = [
            MonitorBarSettings(
                monitorName: monitor.name,
                monitorDisplayId: monitor.displayId,
                revealOnWorkspaceSwitch: true,
                cornerRadius: 4,
                fontScale: 9
            )
        ]
        let settings = WorkspaceBarSettings()
        settings.profileOverride = override
        let resolved = settings.resolved(for: monitor)
        XCTAssertEqual(resolved.cornerRadius, 4)
        XCTAssertEqual(resolved.fontScale, 2)
        XCTAssertTrue(resolved.revealOnWorkspaceSwitch)

        let other = Monitor(
            id: .init(displayId: 8),
            displayId: 8,
            frame: CGRect(x: 800, y: 0, width: 800, height: 600),
            visibleFrame: CGRect(x: 800, y: 0, width: 800, height: 600),
            hasNotch: false,
            name: "Other"
        )
        XCTAssertEqual(settings.resolved(for: other).cornerRadius, 12)
        XCTAssertEqual(settings.resolved(for: other).fontScale, 1.2)
        XCTAssertFalse(settings.resolved(for: other).revealOnWorkspaceSwitch)
    }

    func testNonFiniteAndOutOfRangeDisplayValuesFallBack() {
        let settings = WorkspaceBarSettings()
        settings.update(
            MonitorBarSettings(
                monitorName: monitor.name,
                monitorDisplayId: monitor.displayId,
                cornerRadius: -5,
                outlineWidth: .nan,
                widgetSpacing: 500
            ),
            for: monitor
        )
        let resolved = settings.resolved(for: monitor)
        XCTAssertEqual(resolved.cornerRadius, -1)
        XCTAssertEqual(resolved.outlineWidth, 0)
        XCTAssertEqual(resolved.widgetSpacing, 64)
    }

    func testClickCommandsParseAsStringsAndRejectOtherTypes() throws {
        try write("""
        [profiles.default.workspaceBar]
        rightClickCommand = " control-center toggle "
        middleClickCommand = "   "
        """)
        var problems: [String] = []
        var override = try XCTUnwrap(ShellConfig.load(shellDirectory: root, problems: &problems)?.barOverride)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(override.rightClickCommand, "control-center toggle")
        XCTAssertNil(override.middleClickCommand)
        XCTAssertTrue(override.overriddenKeys.contains("rightClickCommand"))
        XCTAssertFalse(override.overriddenKeys.contains("middleClickCommand"))

        let settings = WorkspaceBarSettings()
        settings.profileOverride = override
        XCTAssertEqual(settings.resolved(for: monitor).rightClickCommand, "control-center toggle")
        XCTAssertEqual(settings.resolved(for: monitor).middleClickCommand, "")

        try write("""
        [profiles.default.workspaceBar]
        height = 30
        rightClickCommand = 4
        middleClickCommand = true
        """)
        problems = []
        override = try XCTUnwrap(ShellConfig.load(shellDirectory: root, problems: &problems)?.barOverride)
        XCTAssertNil(override.rightClickCommand)
        XCTAssertNil(override.middleClickCommand)
        XCTAssertEqual(problems.sorted(), [
            "[workspaceBar] middleClickCommand must be a string with an OmniWM shell command",
            "[workspaceBar] rightClickCommand must be a string with an OmniWM shell command"
        ])
    }

    func testMonitorExportKeepsTheNewKeysOptionalAndRoundTrips() throws {
        var export = SettingsExport.defaults()
        export.monitorBarSettings = [
            MonitorBarSettings(
                monitorName: "Built-in",
                revealOnWorkspaceSwitch: true,
                hideOnOverview: true,
                cornerRadius: 9,
                outlineWidth: 1.5,
                outlineOpacity: 0.4,
                widgetSpacing: 6,
                fontScale: 1.25
            ),
            MonitorBarSettings(monitorName: "External")
        ]
        let data = try SettingsTOMLCodec.encode(export)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "outlineWidth").count - 1, 1)

        let decoded = try SettingsTOMLCodec.decode(data).monitorBarSettings
        XCTAssertEqual(decoded[0].cornerRadius, 9)
        XCTAssertEqual(decoded[0].outlineWidth, 1.5)
        XCTAssertEqual(decoded[0].outlineOpacity, 0.4)
        XCTAssertEqual(decoded[0].widgetSpacing, 6)
        XCTAssertEqual(decoded[0].fontScale, 1.25)
        XCTAssertEqual(decoded[0].revealOnWorkspaceSwitch, true)
        XCTAssertEqual(decoded[0].hideOnOverview, true)
        XCTAssertNil(decoded[1].cornerRadius)
        XCTAssertNil(decoded[1].fontScale)
        XCTAssertNil(decoded[1].revealOnWorkspaceSwitch)
        XCTAssertEqual(decoded[0].overriddenKeys.filter { $0 == "fontScale" }, ["fontScale"])

        let plain = String(decoding: try SettingsTOMLCodec.encode(SettingsExport.defaults()), as: UTF8.self)
        for key in ["outlineWidth", "widgetSpacing", "fontScale", "hideOnOverview"] {
            XCTAssertFalse(plain.contains(key), key)
        }
    }

    func testStyleWritesTheChromeFieldsToWidgets() {
        var style = ShellBarStyle()
        var writer = ShellValueWriter()
        style.write(to: &writer)
        let defaults = writer.bytes
        style.radius = 10
        style.fontScale = 1.5
        style.rightClick = "control-center toggle"
        writer = ShellValueWriter()
        style.write(to: &writer)
        XCTAssertNotEqual(writer.bytes, defaults)
    }

    private func write(_ contents: String) throws {
        try Data(contents.utf8).write(to: root.appendingPathComponent("shell.toml"))
    }
}
