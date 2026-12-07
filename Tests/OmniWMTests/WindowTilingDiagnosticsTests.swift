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

    private func probe(enabling settings: [WindowTilingSettingsProbe.Setting]) -> WindowTilingSettingsProbe {
        probe(Dictionary(uniqueKeysWithValues: WindowTilingSettingsProbe.Setting.allCases.map {
            ($0.preferenceKey, settings.contains($0))
        }))
    }

    private func tilingIssues(_ controller: WMController) -> [DiagnosticsIssue] {
        controller.diagnosticsIssues.filter { $0.id == "window-tiling-conflict" }
    }

    func testRefreshReadsTheInjectedProbe() throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let setting = try XCTUnwrap(WindowTilingSettingsProbe.Setting.allCases.first)
        controller.windowTilingProbe = probe(enabling: [setting])

        controller.refreshDiagnosticsIssues()

        XCTAssertEqual(tilingIssues(controller).map(\.kind), [.windowTilingConflict(settings: [setting.localizedName])])
        controller.windowTilingProbe = probe(enabling: [])
        controller.refreshDiagnosticsIssues()
        XCTAssertTrue(tilingIssues(controller).isEmpty)
    }

    func testDismissHidesTheConflictAndKeepsItHiddenAcrossRefreshes() throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let setting = try XCTUnwrap(WindowTilingSettingsProbe.Setting.allCases.first)
        controller.windowTilingProbe = probe(enabling: [setting])
        controller.refreshDiagnosticsIssues()
        let issue = try XCTUnwrap(tilingIssues(controller).first)

        controller.dismissDiagnosticsIssue(issue)

        XCTAssertTrue(tilingIssues(controller).isEmpty)
        controller.refreshDiagnosticsIssues()
        XCTAssertTrue(tilingIssues(controller).isEmpty)
        let reopened = RuntimeStateStore(directory: controller.settings.runtimeState.directoryURL, deferSaves: false)
        XCTAssertEqual(reopened.dismissedDiagnostics, [try XCTUnwrap(issue.dismissalKey)])
    }

    func testTheConflictReturnsWhenTheEnabledSettingsChange() throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let settings = WindowTilingSettingsProbe.Setting.allCases
        controller.windowTilingProbe = probe(enabling: [settings[0]])
        controller.refreshDiagnosticsIssues()
        controller.dismissDiagnosticsIssue(try XCTUnwrap(tilingIssues(controller).first))
        XCTAssertTrue(tilingIssues(controller).isEmpty)

        controller.windowTilingProbe = probe(enabling: Array(settings.prefix(2)))
        controller.refreshDiagnosticsIssues()

        XCTAssertEqual(
            tilingIssues(controller).map(\.kind),
            [.windowTilingConflict(settings: settings.prefix(2).map(\.localizedName))]
        )
    }

    func testOnlyTheTilingConflictCanBeDismissed() {
        XCTAssertNotNil(DiagnosticsIssue(kind: .windowTilingConflict(settings: ["A", "B"])).dismissalKey)
        XCTAssertNil(DiagnosticsIssue(kind: .accessibilityNotGranted).dismissalKey)
        XCTAssertNotEqual(
            DiagnosticsIssue(kind: .windowTilingConflict(settings: ["A"])).dismissalKey,
            DiagnosticsIssue(kind: .windowTilingConflict(settings: ["A", "B"])).dismissalKey
        )
    }
}
