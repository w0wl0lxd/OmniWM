// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
@testable import OmniWM
import XCTest

final class SettingsConfigIntegrityTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let directory: URL

        var fileURL: URL {
            directory.appendingPathComponent(SettingsFilePersistence.fileName, isDirectory: false)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: Sparse hotkey export

    func testExportWritesOnlyAssignedAndUndoRedoRows() throws {
        let defaults = HotkeyBindingRegistry.defaults()
        // The codec leaves out undo and redo while they keep their default chord.
        let rebuilt = HotkeyBindingRegistry.idsGivenTheirDefaultWhenMissing
        let expected = defaults.filter { !$0.binding.isUnassigned && !rebuilt.contains($0.id) }.map(\.id)
        XCTAssertLessThan(expected.count, defaults.count)

        let toml = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)

        XCTAssertEqual(hotkeyRows(in: toml).compactMap(rowID), expected)
        for row in hotkeyRows(in: toml) {
            XCTAssertFalse(row.contains("binding = \"Unassigned\""), row)
        }
    }

    func testExportOmitsDynamicRowsThatMatchTheirDefaultAndKeepsChangedOnes() throws {
        var export = SettingsExport.defaults()
        export.hotkeyBindings = HotkeyBindingRegistry.reconcilingWorkspaceNumberBindings(
            export.hotkeyBindings,
            workspaceNames: ["10"]
        )
        XCTAssertNotNil(export.hotkeyBindings.first { $0.id == "switchWorkspace.9" })
        let chord = HotkeyTrigger.chord(KeyBinding(keyCode: UInt32(kVK_ANSI_0), modifiers: UInt32(optionKey)))
        let index = try XCTUnwrap(export.hotkeyBindings.firstIndex { $0.id == "switchWorkspace.9" })
        export.hotkeyBindings[index] = try XCTUnwrap(
            HotkeyBindingRegistry.makeBinding(id: "switchWorkspace.9", trigger: chord)
        )

        let toml = String(decoding: try SettingsTOMLCodec.encode(export), as: UTF8.self)
        let ids = hotkeyRows(in: toml).compactMap(rowID)

        XCTAssertTrue(ids.contains("switchWorkspace.9"))
        XCTAssertFalse(ids.contains("moveToWorkspace.9"))
        let decoded = try SettingsTOMLCodec.decode(Data(toml.utf8))
        XCTAssertEqual(decoded.hotkeyBindings.first { $0.id == "switchWorkspace.9" }?.binding, chord)
        XCTAssertNil(decoded.hotkeyBindings.first { $0.id == "moveToWorkspace.9" })
    }

    func testClearedDefaultRowAndUndoRedoSurviveTheSparseRoundTrip() throws {
        var export = SettingsExport.defaults()
        let cleared = try XCTUnwrap(export.hotkeyBindings.first { !$0.binding.isUnassigned && $0.id != "undo" })
        let clearedIndex = try XCTUnwrap(export.hotkeyBindings.firstIndex { $0.id == cleared.id })
        export.hotkeyBindings[clearedIndex] = HotkeyBinding(
            id: cleared.id,
            command: cleared.command,
            binding: .unassigned
        )
        let undoIndex = try XCTUnwrap(export.hotkeyBindings.firstIndex { $0.id == "undo" })
        export.hotkeyBindings[undoIndex] = HotkeyBinding(
            id: "undo",
            command: export.hotkeyBindings[undoIndex].command,
            binding: .unassigned
        )

        let decoded = try SettingsTOMLCodec.decode(SettingsTOMLCodec.encode(export))

        XCTAssertEqual(decoded.hotkeyBindings, export.hotkeyBindings)
        XCTAssertEqual(decoded.hotkeyBindings.first { $0.id == "undo" }?.binding, .unassigned)
    }

    func testFullLegacyFileDecodesToTheSameBindingsAndReEncodesSparse() throws {
        let sparse = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        let present = Set(hotkeyRows(in: sparse).compactMap(rowID))
        let rebuilt = HotkeyBindingRegistry.idsGivenTheirDefaultWhenMissing
        let legacyRows = HotkeyBindingRegistry.defaults()
            .filter { !present.contains($0.id) && !rebuilt.contains($0.id) }.map {
                "\n[[hotkeys]]\nbinding = \"Unassigned\"\nid = \"\($0.id)\"\n"
            }
        XCTAssertFalse(legacyRows.isEmpty)
        let full = Data((sparse + legacyRows.joined()).utf8)

        let decoded = try SettingsTOMLCodec.decode(full)

        XCTAssertEqual(decoded.hotkeyBindings, SettingsExport.defaults().hotkeyBindings)
        XCTAssertEqual(try SettingsTOMLCodec.encode(decoded), Data(sparse.utf8))
        XCTAssertTrue(SettingsTOMLCodec.unknownKeyPaths(in: full).isEmpty)
        XCTAssertEqual(
            try SettingsTOMLCodec.encode(decoded, preservingUnknownKeysFrom: full),
            Data(sparse.utf8)
        )
    }

    func testFileWithoutAnyHotkeyRowLoadsWithUndoAndRedoDefaults() throws {
        var lines: [String] = []
        var skipping = false
        for line in String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
            .components(separatedBy: "\n")
        {
            if line == "[[hotkeys]]" {
                skipping = true
                continue
            }
            if skipping, !line.isEmpty, !line.hasPrefix("[") { continue }
            skipping = false
            lines.append(line)
        }
        let data = Data(lines.joined(separator: "\n").utf8)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("[[hotkeys]]"))

        let decoded = try SettingsTOMLCodec.decode(data)

        XCTAssertEqual(decoded.hotkeyBindings.count, HotkeyBindingRegistry.defaults().count)
        XCTAssertEqual(
            Set(decoded.hotkeyBindings.filter { !$0.binding.isUnassigned }.map(\.id)),
            HotkeyBindingRegistry.idsGivenTheirDefaultWhenMissing
        )
    }

    @MainActor
    func testUnrelatedSettingChangeAndNewWorkspaceLeaveTheHotkeySectionUnchanged() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        try SettingsTOMLCodec.encode(.defaults()).write(to: fixture.fileURL)
        let before = hotkeyRows(in: try String(contentsOf: fixture.fileURL, encoding: .utf8))
        let settings = makeSettingsStore(in: fixture)

        settings.gaps.size += 3
        settings.flushNow()
        settings.workspaces.configurations += [
            WorkspaceConfiguration(id: UUID(), name: "10", monitorAssignment: .main, layoutType: .niri)
        ]
        settings.flushNow()

        let written = try String(contentsOf: fixture.fileURL, encoding: .utf8)
        XCTAssertNotNil(settings.hotkeyBindings.first { $0.id == "switchWorkspace.9" })
        XCTAssertEqual(hotkeyRows(in: written), before)
        XCTAssertTrue(written.contains("name = \"10\""))
    }

    @MainActor
    func testUnknownKeyOnAnOmittedHotkeyRowSurvivesTheSparseSave() throws {
        let sparse = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        let present = Set(hotkeyRows(in: sparse).compactMap(rowID))
        let rebuilt = HotkeyBindingRegistry.idsGivenTheirDefaultWhenMissing
        let omitted = HotkeyBindingRegistry.defaults()
            .filter { !present.contains($0.id) && !rebuilt.contains($0.id) }.map(\.id)
        let carrier = try XCTUnwrap(omitted.last)
        let legacyRows = omitted.map { id in
            let extra = id == carrier ? "futureNote = \"keep\"\n" : ""
            return "\n[[hotkeys]]\nbinding = \"Unassigned\"\n\(extra)id = \"\(id)\"\n"
        }
        let full = Data((sparse + legacyRows.joined()).utf8)
        let decoded = try SettingsTOMLCodec.decode(full)

        let saved = try SettingsTOMLCodec.encode(decoded, preservingUnknownKeysFrom: full)

        let text = String(decoding: saved, as: UTF8.self)
        XCTAssertTrue(text.contains("futureNote = \"keep\""), text)
        XCTAssertEqual(hotkeyRows(in: text).compactMap(rowID), hotkeyRows(in: sparse).compactMap(rowID) + [carrier])
        XCTAssertEqual(try SettingsTOMLCodec.decode(saved).hotkeyBindings, decoded.hotkeyBindings)
    }

    func testSaveWithIdenticalEncodedBytesDoesNotRewriteTheFile() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        try SettingsTOMLCodec.encode(.defaults()).write(to: fixture.fileURL)
        let persistence = makePersistence(in: fixture)
        var export = persistence.load()
        let inode = try fileInode(at: fixture.fileURL)
        let bytes = try Data(contentsOf: fixture.fileURL)

        export.hotkeyBindings = HotkeyBindingRegistry.reconcilingWorkspaceNumberBindings(
            export.hotkeyBindings,
            workspaceNames: ["10"]
        )
        try persistence.saveImmediately(export)

        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), bytes)
        XCTAssertEqual(try fileInode(at: fixture.fileURL), inode)
    }

    // MARK: Rejected first load

    @MainActor
    func testUnknownHotkeyIDAtLaunchNamesTheIDAndNoSaveReplacesTheFile() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let data = try canonicalData(appending: "[[hotkeys]]\nbinding = \"Option+H\"\nid = \"focus.nowhere\"\n")
        try data.write(to: fixture.fileURL)
        let persistence = makePersistence(in: fixture)

        let outcome = persistence.loadOutcome()

        XCTAssertNil(outcome.export)
        guard case let .invalidRejected(reason) = try XCTUnwrap(outcome.notice) else {
            return XCTFail("Expected an invalid-rejected notice")
        }
        XCTAssertTrue(reason.contains("focus.nowhere"), reason)
        persistence.save(.defaults())
        persistence.scheduleSave(.defaults())
        persistence.flushNow()
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path), [
            SettingsFilePersistence.fileName
        ])
    }

    @MainActor
    func testDuplicateHotkeyIDAtLaunchKeepsTheFileUntilItDecodes() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let duplicated = try XCTUnwrap(HotkeyBindingRegistry.defaults().first { !$0.binding.isUnassigned }).id
        let data = try canonicalData(appending: "[[hotkeys]]\nbinding = \"Unassigned\"\nid = \"\(duplicated)\"\n")
        try data.write(to: fixture.fileURL)
        let persistence = makePersistence(in: fixture)

        let outcome = persistence.loadOutcome()

        guard case let .invalidRejected(reason) = try XCTUnwrap(outcome.notice) else {
            return XCTFail("Expected an invalid-rejected notice")
        }
        XCTAssertTrue(reason.contains(duplicated), reason)
        persistence.save(.defaults())
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), data)
    }

    @MainActor
    func testSettingsStoreKeepsARejectedFileThroughUIChangesAndResumesAfterTheFileIsFixed() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let data = try canonicalData(appending: "[[hotkeys]]\nbinding = \"Option+H\"\nid = \"focus.nowhere\"\n")
        try data.write(to: fixture.fileURL)
        let persistence = makePersistence(in: fixture)
        let settings = makeSettingsStore(in: fixture, persistence: persistence)
        guard case .invalidRejected = settings.configNotice else {
            return XCTFail("Expected the rejected file to publish a notice")
        }

        settings.gaps.size += 5
        settings.flushNow()

        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), data)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: fixture.directory.appendingPathComponent(SettingsFilePersistence.corruptFileName).path
        ))

        var repaired = SettingsExport.defaults()
        repaired.gaps.size = 21
        try SettingsTOMLCodec.encode(repaired).write(to: fixture.fileURL, options: .atomic)
        persistence.handlePossibleSettingsFileChange()

        XCTAssertNil(settings.configNotice)
        XCTAssertEqual(settings.gaps.size, 21)
        settings.gaps.size = 27
        settings.flushNow()
        XCTAssertEqual(try SettingsTOMLCodec.decode(Data(contentsOf: fixture.fileURL)).gaps.size, 27)
    }

    @MainActor
    func testExplicitSaveStillSecuresTheRejectedBytes() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let data = try canonicalData(appending: "[[hotkeys]]\nbinding = \"Option+H\"\nid = \"focus.nowhere\"\n")
        try data.write(to: fixture.fileURL)
        let persistence = makePersistence(in: fixture)
        XCTAssertNil(persistence.loadOutcome().export)

        let notice = try XCTUnwrap(persistence.saveImmediately(.defaults()))

        guard case let .recoveredInvalid(backupURL, _) = notice else {
            return XCTFail("Expected the explicit save to back up the rejected file")
        }
        XCTAssertEqual(try Data(contentsOf: backupURL), data)
    }

    @MainActor
    func testExplicitSaveResumesAutosaveAfterARejectedLaunch() throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let data = try canonicalData(appending: "[[hotkeys]]\nbinding = \"Option+H\"\nid = \"focus.nowhere\"\n")
        try data.write(to: fixture.fileURL)
        let persistence = makePersistence(in: fixture)
        XCTAssertNil(persistence.loadOutcome().export)
        try persistence.saveImmediately(.defaults())

        var changed = SettingsExport.defaults()
        changed.gaps.size += 7
        persistence.save(changed)

        XCTAssertEqual(try SettingsTOMLCodec.decode(Data(contentsOf: fixture.fileURL)).gaps.size, changed.gaps.size)
    }

    // MARK: Helpers

    private func hotkeyRows(in toml: String) -> [String] {
        var rows: [String] = []
        var current: [String]?
        for line in toml.components(separatedBy: "\n") {
            if line == "[[hotkeys]]" {
                if let current { rows.append(current.joined(separator: "\n")) }
                current = []
            } else if current != nil, line.isEmpty || line.hasPrefix("[") {
                if let finished = current { rows.append(finished.joined(separator: "\n")) }
                current = nil
            } else if current != nil {
                current?.append(line)
            }
        }
        if let current { rows.append(current.joined(separator: "\n")) }
        return rows
    }

    private func rowID(_ row: String) -> String? {
        let prefix = "id = \""
        return row.components(separatedBy: "\n")
            .first { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count).dropLast()) }
    }

    private func canonicalData(appending text: String) throws -> Data {
        let canonical = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        return Data((canonical + "\n" + text).utf8)
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMSettingsConfigIntegrityTests-\(UUID().uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return Fixture(root: root, directory: directory)
    }

    @MainActor
    private func makePersistence(in fixture: Fixture) -> SettingsFilePersistence {
        SettingsFilePersistence(directory: fixture.directory, startWatching: false, deferSaves: false)
    }

    @MainActor
    private func makeSettingsStore(
        in fixture: Fixture,
        persistence: SettingsFilePersistence? = nil
    ) -> SettingsStore {
        SettingsStore(
            persistence: persistence ?? makePersistence(in: fixture),
            runtimeState: RuntimeStateStore(
                directory: fixture.root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: true
        )
    }

    private func fileInode(at url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap((attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
    }
}
