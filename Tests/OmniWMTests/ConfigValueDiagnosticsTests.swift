// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

final class ConfigValueDiagnosticsTests: XCTestCase {
    func testDistanceCountsAdjacentTranspositionAsOneEdit() {
        XCTAssertEqual(ConfigKeySuggestion.distance("ab", "ba"), 1)
        XCTAssertEqual(ConfigKeySuggestion.distance("infinteloop", "infiniteloop"), 1)
        XCTAssertEqual(ConfigKeySuggestion.distance("", "abc"), 3)
        XCTAssertEqual(ConfigKeySuggestion.distance("same", "same"), 0)
        XCTAssertEqual(ConfigKeySuggestion.distance("kitten", "sitting"), 3)
    }

    func testShortKeysTolerateOneEditAndLongKeysTolerateTwo() {
        XCTAssertEqual(ConfigKeySuggestion.maximumDistance(forKeyLength: 4), 1)
        XCTAssertEqual(ConfigKeySuggestion.maximumDistance(forKeyLength: 5), 2)
        XCTAssertEqual(ConfigKeySuggestion.nearest(to: "gapz", in: ["gaps", "mode"]), "gaps")
        XCTAssertNil(ConfigKeySuggestion.nearest(to: "gp", in: ["gaps"]))
        XCTAssertEqual(ConfigKeySuggestion.nearest(to: "gapsxx", in: ["gaps"]), "gaps")
        XCTAssertNil(ConfigKeySuggestion.nearest(to: "gapsxxx", in: ["gaps"]))
    }

    func testNearestIgnoresCaseAndBreaksTiesBySortedOrder() {
        XCTAssertEqual(ConfigKeySuggestion.nearest(to: "INFINITELOOP", in: ["infiniteLoop"]), "infiniteLoop")
        XCTAssertEqual(ConfigKeySuggestion.nearest(to: "abcd", in: ["abce", "abcf"]), "abce")
    }

    func testUnknownKeyCarriesNearestKeyHintWithTablePath() throws {
        let base = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        let range = try XCTUnwrap(base.range(of: "infiniteLoop = "))
        let typo = base.replacingCharacters(in: range, with: "infinteLoop = false\ninfiniteLoop = ")

        let unknown = SettingsTOMLCodec.unknownKeys(in: Data(typo.utf8))

        XCTAssertEqual(unknown, [UnknownTOMLKey(path: "niri.infinteLoop", suggestion: "niri.infiniteLoop")])
        XCTAssertEqual(SettingsTOMLCodec.unknownKeyPaths(in: Data(typo.utf8)), ["niri.infinteLoop"])
    }

    func testUnknownKeyFarFromEveryKnownKeyHasNoHint() throws {
        let base = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        let unknown = SettingsTOMLCodec.unknownKeys(in: Data(("zzzzqqqq = 1\n" + base).utf8))
        XCTAssertEqual(unknown, [UnknownTOMLKey(path: "zzzzqqqq", suggestion: nil)])
    }

    func testIssueMessageRendersDidYouMean() throws {
        let base = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        let range = try XCTUnwrap(base.range(of: "infiniteLoop = "))
        let typo = base.replacingCharacters(in: range, with: "infinteLoop = false\ninfiniteLoop = ")
        let fixture = try makeFixture(Data(typo.utf8))
        defer { fixture.remove() }

        let issues = SettingsConfigDiagnostics.issues(directoryURL: fixture.directory)

        XCTAssertEqual(issues.count, 1)
        guard case let .unknownConfigKeys(paths, suggestions) = try XCTUnwrap(issues.first).kind else {
            return XCTFail("Expected unknownConfigKeys")
        }
        XCTAssertEqual(paths, ["niri.infinteLoop"])
        XCTAssertEqual(suggestions, ["niri.infinteLoop": "niri.infiniteLoop"])
        XCTAssertTrue(try XCTUnwrap(issues.first).message
            .contains("niri.infinteLoop (did you mean niri.infiniteLoop?)"))
    }

    func testDefaultExportHasNoClampedValuesOrIssues() throws {
        let data = try SettingsTOMLCodec.encode(.defaults())
        XCTAssertEqual(SettingsClampReport.entries(in: data), [])
        let fixture = try makeFixture(data)
        defer { fixture.remove() }
        XCTAssertTrue(SettingsConfigDiagnostics.issues(directoryURL: fixture.directory, monitors: [makeMonitor()])
            .isEmpty)
    }

    func testOutOfRangeIntegerAndFloatValuesAreReportedWithAppliedValue() throws {
        let data = try replacing(
            ["wheelActionCooldownMs": "5000", "scrollSensitivity": "500.0", "resizeStepPercent": "0"],
            in: SettingsTOMLCodec.encode(.defaults())
        )

        let entries = SettingsClampReport.entries(in: data)

        XCTAssertEqual(entries, [
            SettingsClampEntry(key: "gestures.scrollSensitivity", value: "500.0", applied: "100.0"),
            SettingsClampEntry(key: "gestures.wheelActionCooldownMs", value: "5000", applied: "2000"),
            SettingsClampEntry(key: "niri.resizeStepPercent", value: "0", applied: "1")
        ])
    }

    func testInRangeBoundaryValuesAreNotReported() throws {
        let data = try replacing(
            ["wheelActionCooldownMs": "2000", "resizeStepPercent": "100"],
            in: SettingsTOMLCodec.encode(.defaults())
        )
        XCTAssertEqual(SettingsClampReport.entries(in: data), [])
    }

    func testEdgeNavigationIntervalIsReportedOnlyOutsideItsRange() throws {
        let rounded = try replacing(["edgeNavigationInterval": "0.3"], in: SettingsTOMLCodec.encode(.defaults()))
        XCTAssertEqual(SettingsClampReport.entries(in: rounded), [])

        let outside = try replacing(["edgeNavigationInterval": "5.0"], in: SettingsTOMLCodec.encode(.defaults()))
        XCTAssertEqual(SettingsClampReport.entries(in: outside), [
            SettingsClampEntry(key: "focus.edgeNavigationInterval", value: "5.0", applied: "2.0")
        ])
    }

    func testTabRailSegmentWidthAndGapAreReportedWhenClamped() throws {
        let data = try replacing(
            ["segmentWidth": "40.0", "segmentGap": "-2.0"],
            in: SettingsTOMLCodec.encode(.defaults())
        )
        XCTAssertEqual(SettingsClampReport.entries(in: data), [
            SettingsClampEntry(key: "appearance.tabRail.segmentGap", value: "-2.0", applied: "0.0"),
            SettingsClampEntry(key: "appearance.tabRail.segmentWidth", value: "40.0", applied: "12.0")
        ])
    }

    func testRejectedFileHasNoClampOrUnknownKeyEntries() throws {
        var export = SettingsExport.defaults()
        export.gestures.scrollEnabled = false
        export.gestures.workspaceSwipeEnabled = true
        export.gestures.workspaceSwipeFingerCount = .four
        export.gestures.workspaceSwipeAxis = .vertical
        export.gestures.overviewGestureEnabled = true
        export.gestures.overviewGestureFingerCount = .four
        let data = try replacing(["scrollSensitivity": "500.0"], in: SettingsTOMLCodec.encode(export))
        let fixture = try makeFixture(data)
        defer { fixture.remove() }

        let analysis = SettingsFileAnalysis(data: data)

        XCTAssertNil(analysis.export)
        XCTAssertTrue(analysis.clampedValues.isEmpty)
        XCTAssertTrue(analysis.unknownKeys.isEmpty)
        XCTAssertTrue(SettingsConfigDiagnostics.issues(
            directoryURL: fixture.directory,
            monitors: [makeMonitor(vertical: true)]
        ).isEmpty)
    }

    @MainActor
    func testClampIssueDoesNotChangeTheFileAndKeepsItWritable() throws {
        let data = try replacing(["wheelActionCooldownMs": "5000"], in: SettingsTOMLCodec.encode(.defaults()))
        let fixture = try makeFixture(data)
        defer { fixture.remove() }

        let issues = SettingsConfigDiagnostics.issues(directoryURL: fixture.directory)

        XCTAssertEqual(issues.map(\.id), ["clamped-config-values"])
        XCTAssertTrue(try XCTUnwrap(issues.first).message
            .contains("gestures.wheelActionCooldownMs = 5000, applied as 2000"))
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), data)
        let persistence = SettingsFilePersistence(directory: fixture.directory, startWatching: false, deferSaves: false)
        XCTAssertFalse(persistence.settingsWritesBlocked)
    }

    @MainActor
    func testGestureConflictOnlyOnVerticalDisplayIsAnIssueNotARejection() throws {
        var export = SettingsExport.defaults()
        export.gestures.scrollEnabled = true
        export.gestures.fingerCount = .four
        export.gestures.workspaceSwipeEnabled = false
        export.gestures.overviewGestureEnabled = true
        export.gestures.overviewGestureFingerCount = .four
        let data = try SettingsTOMLCodec.encode(export)
        let fixture = try makeFixture(data)
        defer { fixture.remove() }

        XCTAssertTrue(SettingsConfigDiagnostics.issues(
            directoryURL: fixture.directory,
            monitors: [makeMonitor(vertical: false)]
        ).isEmpty)
        XCTAssertTrue(SettingsConfigDiagnostics.issues(directoryURL: fixture.directory).isEmpty)

        let issues = SettingsConfigDiagnostics.issues(
            directoryURL: fixture.directory,
            monitors: [makeMonitor(vertical: true)]
        )

        XCTAssertEqual(issues.map(\.id), ["gesture-conflict-on-displays"])
        let issue = try XCTUnwrap(issues.first)
        XCTAssertEqual(issue.severity, .warning)
        XCTAssertFalse(issue.message.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), data)
        let vertical = makeMonitor(vertical: true)
        let persistence = SettingsFilePersistence(
            directory: fixture.directory,
            startWatching: false,
            deferSaves: false,
            monitorProvider: { [vertical] }
        )
        XCTAssertEqual(persistence.loadOutcome().export, export)
        XCTAssertFalse(persistence.settingsWritesBlocked)
    }

    func testGestureConflictOnEveryDisplaySetIsLeftToTheRejectionNotice() throws {
        var export = SettingsExport.defaults()
        export.gestures.scrollEnabled = false
        export.gestures.workspaceSwipeEnabled = true
        export.gestures.workspaceSwipeFingerCount = .four
        export.gestures.workspaceSwipeAxis = .vertical
        export.gestures.overviewGestureEnabled = true
        export.gestures.overviewGestureFingerCount = .four
        let fixture = try makeFixture(SettingsTOMLCodec.encode(export))
        defer { fixture.remove() }

        let issues = SettingsConfigDiagnostics.issues(
            directoryURL: fixture.directory,
            monitors: [makeMonitor(vertical: true)]
        )

        XCTAssertTrue(issues.isEmpty)
    }

    // MARK: Helpers

    private struct Fixture {
        let root: URL
        let directory: URL
        var fileURL: URL {
            directory.appendingPathComponent(SettingsFilePersistence.fileName)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makeFixture(_ data: Data) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMConfigValueDiag-\(UUID().uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = Fixture(root: root, directory: directory)
        try data.write(to: fixture.fileURL)
        return fixture
    }

    private func replacing(_ values: [String: String], in data: Data) throws -> Data {
        var remaining = Set(values.keys)
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n").map { line -> String in
            guard let key = line.components(separatedBy: " = ").first, let value = values[key] else { return line }
            remaining.remove(key)
            return "\(key) = \(value)"
        }
        XCTAssertTrue(remaining.isEmpty, "Keys absent from the canonical file: \(remaining)")
        return Data(lines.joined(separator: "\n").utf8)
    }

    private func makeMonitor(vertical: Bool = false) -> Monitor {
        let frame = CGRect(x: 0, y: 0, width: vertical ? 900 : 1440, height: vertical ? 1440 : 900)
        return Monitor(
            id: .init(displayId: 42),
            displayId: 42,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "Diagnostics Test Monitor"
        )
    }
}
