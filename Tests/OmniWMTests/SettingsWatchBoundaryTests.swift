// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class SettingsWatchBoundaryTests: XCTestCase {
    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try SettingsFileAccess.ensureDirectoryExists(at: directory)
        return try URL(fileURLWithPath: SettingsFileAccess.canonicalURL(for: directory).path, isDirectory: true)
    }

    func testBlockedAncestorCanBeReplacedWithoutWatchingEveryRegularFileParent() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let blocked = root.appendingPathComponent("modules")
        try Data().write(to: blocked)
        let missing = blocked.appendingPathComponent("helper.luau")
        XCTAssertTrue(SettingsFileObservationDirectories.linkParents(for: [missing]).contains(root))
        XCTAssertFalse(SettingsFileObservationDirectories.linkParents(for: [blocked]).contains(root))
    }

    func testFinalLinkParentRemainsObservableWhenTheLinkBudgetRunsOut() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let terminal = root.appendingPathComponent("last", isDirectory: true)
        try SettingsFileAccess.ensureDirectoryExists(at: terminal)
        let finalLink = terminal.appendingPathComponent("helper.luau")
        try FileManager.default.createSymbolicLink(atPath: finalLink.path, withDestinationPath: "missing")
        var link = finalLink
        for index in 0 ..< MAXSYMLINKS {
            let next = root.appendingPathComponent("alias-\(index)")
            try FileManager.default.createSymbolicLink(atPath: next.path, withDestinationPath: link.path)
            link = next
        }
        let parents = SettingsFileObservationDirectories.linkParents(for: [link])
        XCTAssertTrue(parents.contains(terminal))
    }

    func testSharedAncestorCacheIsRebuiltAfterLinkRetargeting() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appendingPathComponent("shared", isDirectory: true)
        let first = root.appendingPathComponent("first", isDirectory: true)
        let second = root.appendingPathComponent("second", isDirectory: true)
        try SettingsFileAccess.ensureDirectoryExists(at: first)
        try SettingsFileAccess.ensureDirectoryExists(at: second)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "first")
        let file = root.appendingPathComponent("settings.luau")
        let watch = SettingsFileObservation(directoryURL: root, fileURL: file)
        watch.start()
        defer { watch.stop() }
        let files = Set(["a", "b"].map { link.appendingPathComponent($0) })
        let inputs = Dictionary(uniqueKeysWithValues: files.map { ($0, SettingsFileAccess.currentFingerprint(at: $0)) })
        watch.refresh(files: inputs)
        XCTAssertEqual(watch.filesAffected(by: first), files)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "second")
        watch.refresh(files: inputs)
        XCTAssertEqual(watch.filesAffected(by: second), files)
        XCTAssertFalse(watch.isWatchingDirectory(at: first))
    }

    func testAttributeChangesReachOnlyActiveFileWatches() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("settings.luau")
        let other = root.appendingPathComponent("removed.luau")
        try Data().write(to: file)
        try Data().write(to: other)
        let watch = SettingsFileObservation(directoryURL: root, fileURL: file)
        watch.start()
        defer { watch.stop() }
        let changed = expectation(description: "File attributes changed")
        changed.assertForOverFulfill = false
        watch.onPossibleChange = { url in
            if url == other { XCTFail("Retired watch delivered a stale event") }
            if url == file { changed.fulfill() }
        }
        watch.refresh(files: [other: SettingsFileAccess.currentFingerprint(at: other)])
        let attributes: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 100)]
        try FileManager.default.setAttributes(attributes, ofItemAtPath: other.path)
        watch.refresh()
        try FileManager.default.setAttributes(attributes, ofItemAtPath: file.path)
        await fulfillment(of: [changed], timeout: failureBound)
    }
}
