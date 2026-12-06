// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class TileStandardWindowsTests: XCTestCase {
    private func facts(
        role: String = kAXWindowRole as String,
        subrole: String? = kAXStandardWindowSubrole as String,
        hasCloseButton: Bool = true,
        hasFullscreenButton: Bool = false,
        appPolicy: NSApplication.ActivationPolicy = .regular
    ) -> WindowRuleFacts {
        WindowRuleFacts(
            appName: "Test",
            ax: AXWindowFacts(
                role: role,
                subrole: subrole,
                title: "Window",
                hasCloseButton: hasCloseButton,
                hasFullscreenButton: hasFullscreenButton,
                fullscreenButtonEnabled: hasFullscreenButton,
                hasZoomButton: true,
                hasMinimizeButton: true,
                appPolicy: appPolicy,
                bundleId: "com.test.app",
                attributeFetchSucceeded: true,
                isMain: false,
                isModal: false
            ),
            sizeConstraints: nil,
            windowServer: nil
        )
    }

    private func disposition(_ facts: WindowRuleFacts, tiles: Bool) -> WindowDecisionDisposition {
        let engine = WindowRuleEngine()
        engine.tilesStandardWindows = tiles
        engine.rebuild(rules: [])
        return engine.decision(for: facts, token: nil, appFullscreen: false).disposition
    }

    func testStandardWindowWithoutFullscreenButtonFloatsByDefaultAndTilesWhenOptedIn() {
        let window = facts()

        XCTAssertEqual(disposition(window, tiles: false), .floating)
        XCTAssertEqual(disposition(window, tiles: true), .managed)
    }

    func testStandardWindowWithDisabledFullscreenButtonTilesWhenOptedIn() {
        let window = WindowRuleFacts(
            appName: "Test",
            ax: AXWindowFacts(
                role: kAXWindowRole as String,
                subrole: kAXStandardWindowSubrole as String,
                title: "Window",
                hasCloseButton: true,
                hasFullscreenButton: true,
                fullscreenButtonEnabled: false,
                hasZoomButton: true,
                hasMinimizeButton: true,
                appPolicy: .regular,
                bundleId: "com.test.app",
                attributeFetchSucceeded: true,
                isMain: false,
                isModal: false
            ),
            sizeConstraints: nil,
            windowServer: nil
        )

        XCTAssertEqual(disposition(window, tiles: false), .floating)
        XCTAssertEqual(disposition(window, tiles: true), .managed)
    }

    func testDialogsSheetsAndSystemDialogsStillFloatWhenOptedIn() {
        let notStandard: [(role: String, subrole: String?)] = [
            (kAXWindowRole as String, kAXDialogSubrole as String),
            (kAXWindowRole as String, kAXSystemDialogSubrole as String),
            (kAXWindowRole as String, kAXFloatingWindowSubrole as String),
            (kAXSheetRole as String, nil)
        ]
        for row in notStandard {
            let window = facts(role: row.role, subrole: row.subrole)
            XCTAssertNotEqual(disposition(window, tiles: true), .managed, "\(row.role) \(row.subrole ?? "nil")")
        }
    }

    func testAccessoryAppsAndWindowsWithoutACloseButtonStillFloatWhenOptedIn() {
        XCTAssertNotEqual(disposition(facts(appPolicy: .accessory), tiles: true), .managed)
        XCTAssertNotEqual(disposition(facts(hasCloseButton: false), tiles: true), .managed)
    }

    func testAnAppRuleStillWinsOverTheOptIn() {
        let engine = WindowRuleEngine()
        engine.tilesStandardWindows = true
        engine.rebuild(rules: [AppRule(bundleId: "com.test.app", layout: .float)])

        XCTAssertEqual(engine.decision(for: facts(), token: nil, appFullscreen: false).disposition, .floating)
    }

    func testWindowThatAlreadyTilesIsUnchangedByTheOptIn() {
        let window = facts(hasFullscreenButton: true)

        XCTAssertEqual(disposition(window, tiles: false), .managed)
        XCTAssertEqual(disposition(window, tiles: true), .managed)
    }

    func testSettingDefaultsOffAndRoundTripsThroughTOML() throws {
        var export = SettingsExport.defaults()
        XCTAssertFalse(export.tileStandardWindows)

        export.tileStandardWindows = true
        let data = try SettingsTOMLCodec.encode(export)
        XCTAssertTrue(try SettingsTOMLCodec.decode(data).tileStandardWindows)
        XCTAssertFalse(SettingsTOMLCodec.unknownKeyPaths(in: data).contains("general.tileStandardWindows"))

        export.tileStandardWindows = false
        let text = try XCTUnwrap(String(data: SettingsTOMLCodec.encode(export), encoding: .utf8))
        let omitted = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("tileStandardWindows = ") }
            .joined(separator: "\n")
        XCTAssertFalse(try SettingsTOMLCodec.decode(Data(omitted.utf8)).tileStandardWindows)
    }
}
