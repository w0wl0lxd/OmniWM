// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class WindowTilingDiagnosticsTests: XCTestCase {
    private func probe(_ values: [String: Bool]) -> WindowTilingSettingsProbe {
        WindowTilingSettingsProbe(
            preferenceReader: { key, _ in values[key].map { NSNumber(value: $0) } },
            domainSynchronizer: { _ in },
            urlOpener: { _ in }
        )
    }

    func testEachEnabledKeyYieldsOneIssueNamingOnlyThatSetting() throws {
        for setting in WindowTilingSettingsProbe.Setting.allCases {
            var values = Dictionary(
                uniqueKeysWithValues: WindowTilingSettingsProbe.Setting.allCases.map { ($0.preferenceKey, false) }
            )
            values[setting.preferenceKey] = true

            let issues = DiagnosticsIssueAggregator.windowTilingIssues(probe: probe(values))

            XCTAssertEqual(issues.count, 1)
            let issue = try XCTUnwrap(issues.first)
            XCTAssertEqual(issue.kind, .windowTilingConflict(settings: [setting.localizedName]))
            XCTAssertEqual(issue.id, "window-tiling-conflict")
            XCTAssertEqual(issue.severity, .warning)
            XCTAssertTrue(issue.localizedMessage.contains(setting.localizedName))
        }
    }

    func testAllEnabledListsEverySettingInOneIssue() {
        let issues = DiagnosticsIssueAggregator.windowTilingIssues(probe: probe([:]))

        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(
            issues.first?.kind,
            .windowTilingConflict(settings: WindowTilingSettingsProbe.Setting.allCases.map(\.localizedName))
        )
    }

    func testAllOffYieldsNoIssue() {
        let values = Dictionary(
            uniqueKeysWithValues: WindowTilingSettingsProbe.Setting.allCases.map { ($0.preferenceKey, false) }
        )

        XCTAssertTrue(DiagnosticsIssueAggregator.windowTilingIssues(probe: probe(values)).isEmpty)
    }

    func testIssueOpensDesktopAndDockSettingsAndOffersNoDefaultsWrite() throws {
        let issue = try XCTUnwrap(DiagnosticsIssueAggregator.windowTilingIssues(probe: probe([:])).first)

        XCTAssertEqual(issue.systemSettingsURLString, WindowTilingSettingsProbe.desktopAndDockSettingsURLString)
        XCTAssertFalse(issue.revealsConfigFolder)
    }
}
