// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class ClipboardHistoryPersistenceTests: XCTestCase {
    func testMetadataOnlyChangeRewritesOnlyTheIndex() async throws {
        let fixture = try makeFixture(maxItems: 200)
        var firstID: UUID?
        for number in 0 ..< 200 {
            let snapshots = await fixture.store.handleCapture(capture("item-\(number)", padding: 20_000))
            firstID = firstID ?? snapshots.first?.id
        }
        try await fixture.store.flush()
        let payloadBytes = 200 * 20_000
        XCTAssertGreaterThan(fixture.writes.total, payloadBytes)

        fixture.writes.reset()
        let used = await fixture.store.itemForUse(id: try XCTUnwrap(firstID))
        XCTAssertNotNil(used)
        try await fixture.store.flush()

        XCTAssertEqual(fixture.writes.sizes.count, 1)
        XCTAssertGreaterThan(fixture.writes.total, 0)
        XCTAssertLessThan(fixture.writes.total, 1_000_000)
        XCTAssertEqual(try blobCount(fixture), 200)
    }

    func testNewCopyWritesOneBlobAndTheIndex() async throws {
        let fixture = try makeFixture(maxItems: 50)
        for number in 0 ..< 50 {
            _ = await fixture.store.handleCapture(capture("item-\(number)", padding: 10_000))
        }
        try await fixture.store.flush()

        fixture.writes.reset()
        _ = await fixture.store.handleCapture(capture("fresh", padding: 10_000))
        try await fixture.store.flush()

        XCTAssertEqual(fixture.writes.sizes.count, 2)
        XCTAssertLessThan(fixture.writes.total, 200_000)
    }

    func testRecencyOnlyChangeWaitsLongerAndNeverLengthensPendingSave() async throws {
        let sleeper = RecordingSleeper()
        var requests = sleeper.requests.makeAsyncIterator()
        let fixture = try makeFixture(maxItems: 10, sleeper: sleeper)
        let captured = await fixture.store.handleCapture(capture("first"))
        let id = try XCTUnwrap(captured.first?.id)
        let firstDuration = await requests.next()
        XCTAssertEqual(firstDuration, ClipboardHistoryStore.saveDelay)
        let pending = await fixture.store.saveTask

        _ = await fixture.store.itemForUse(id: id)
        let afterUse = await fixture.store.saveTask
        XCTAssertEqual(pending, afterUse)
        XCTAssertEqual(afterUse?.isCancelled, false)

        try await fixture.store.flush()
        _ = await fixture.store.itemForUse(id: id)
        let recencyDuration = await requests.next()
        XCTAssertEqual(recencyDuration, ClipboardHistoryStore.recencySaveDelay)
        XCTAssertGreaterThan(ClipboardHistoryStore.recencySaveDelay, ClipboardHistoryStore.saveDelay)

        _ = await fixture.store.handleCapture(capture("second"))
        let urgentDuration = await requests.next()
        XCTAssertEqual(urgentDuration, ClipboardHistoryStore.saveDelay)
    }

    func testRecencyOrderSurvivesFlushAndReload() async throws {
        let fixture = try makeFixture(maxItems: 10)
        let first = await fixture.store.handleCapture(capture("first"))
        let firstID = try XCTUnwrap(first.first?.id)
        _ = await fixture.store.handleCapture(capture("second"))
        _ = await fixture.store.itemForUse(id: firstID)
        try await fixture.store.flush()

        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(persistence.load().map(\.title), ["first", "second"])
    }

    func testLegacySingleFileMigratesWithoutLosingItems() throws {
        let fixture = try makeFixture(maxItems: 10)
        let legacy = [
            item("one", pinned: true),
            item("two", recognizedText: "scanned"),
            item("three", padding: 5_000)
        ]
        try JSONEncoder().encode(legacy).write(to: fixture.fileURL)

        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        let loaded = persistence.load()

        XCTAssertEqual(loaded, legacy)
        let migratedData = try Data(contentsOf: fixture.fileURL)
        XCTAssertNil(try? JSONDecoder().decode([ClipboardHistoryItem].self, from: migratedData))
        XCTAssertEqual(try blobCount(fixture), 3)
        let stagingPath = fixture.fileURL.appendingPathExtension("migrating").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingPath))
        var reopened = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(reopened.load(), legacy)
    }

    func testMigratedHistoryLoadsThroughStoreAndKeepsWorking() async throws {
        let fixture = try makeFixture(maxItems: 10)
        let legacy = [item("one"), item("two")]
        try JSONEncoder().encode(legacy).write(to: fixture.fileURL)

        let loaded = await fixture.store.load()
        XCTAssertEqual(loaded.map(\.title), ["one", "two"])
        _ = await fixture.store.handleCapture(capture("three"))
        try await fixture.store.flush()

        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(persistence.load().map(\.title), ["three", "one", "two"])
    }

    func testFailedMigrationLeavesLegacyFileIntactAndItemsAvailable() throws {
        let fixture = try makeFixture(maxItems: 10)
        let legacy = [item("one"), item("two")]
        try JSONEncoder().encode(legacy).write(to: fixture.fileURL)
        let originalData = try Data(contentsOf: fixture.fileURL)
        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        try Data("not a directory".utf8).write(to: persistence.blobDirectoryURL)

        let loaded = persistence.load()

        XCTAssertEqual(loaded, legacy)
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), originalData)
    }

    func testInterruptedMigrationLeavesLegacyFileAndRetriesCleanly() throws {
        let fixture = try makeFixture(maxItems: 10)
        let legacy = [item("one"), item("two")]
        try JSONEncoder().encode(legacy).write(to: fixture.fileURL)
        let originalData = try Data(contentsOf: fixture.fileURL)
        let stagingURL = fixture.fileURL.appendingPathExtension("migrating")
        try Data("{ truncated".utf8).write(to: stagingURL)
        let blobDirectory = ClipboardHistoryPersistence(fileURL: fixture.fileURL).blobDirectoryURL
        try FileManager.default.createDirectory(at: blobDirectory, withIntermediateDirectories: true)
        let stray = try XCTUnwrap(ClipboardHistoryPersistence.blobFileName(digest: legacy[0].digest))
        try JSONEncoder().encode(legacy[0].contents).write(to: blobDirectory.appendingPathComponent(stray))

        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), originalData)
        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        let loaded = persistence.load()

        XCTAssertEqual(loaded, legacy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingURL.path))
        let migratedData = try Data(contentsOf: fixture.fileURL)
        XCTAssertNil(try? JSONDecoder().decode([ClipboardHistoryItem].self, from: migratedData))
        XCTAssertEqual(try blobCount(fixture), 2)
    }

    func testPruningAndDeletionRemoveOrphanBlobs() async throws {
        let fixture = try makeFixture(maxItems: 2)
        let first = await fixture.store.handleCapture(capture("a"))
        let firstID = try XCTUnwrap(first.first?.id)
        _ = await fixture.store.handleCapture(capture("b"))
        _ = await fixture.store.handleCapture(capture("c"))
        try await fixture.store.flush()
        XCTAssertEqual(try blobCount(fixture), 2)
        let retained = await fixture.store.item(id: firstID)
        XCTAssertNil(retained)

        let remaining = await fixture.store.paletteItems()
        let newestID = try XCTUnwrap(remaining.first?.id)
        _ = await fixture.store.delete(id: newestID)
        try await fixture.store.flush()
        XCTAssertEqual(try blobCount(fixture), 1)

        _ = try await fixture.store.clear(epoch: 1)
        XCTAssertEqual(try blobCount(fixture), 0)
    }

    func testSharedDigestBlobSurvivesUntilLastReferenceIsRemoved() throws {
        let fixture = try makeFixture(maxItems: 10)
        let original = item("same")
        let duplicate = item("same")
        XCTAssertEqual(original.digest, duplicate.digest)
        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)

        try persistence.save([original, duplicate])
        XCTAssertEqual(try blobCount(fixture), 1)
        try persistence.save([duplicate])
        XCTAssertEqual(try blobCount(fixture), 1)
        try persistence.save([])
        XCTAssertEqual(try blobCount(fixture), 0)
    }

    func testIndexEntryWithUnsafeDigestIsDropped() throws {
        let fixture = try makeFixture(maxItems: 10)
        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        try persistence.save([item("kept")])
        var index = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture.fileURL)) as? [String: Any]
        )
        var entries = try XCTUnwrap(index["items"] as? [[String: Any]])
        var tampered = entries[0]
        tampered["digest"] = "../../escape"
        entries.append(tampered)
        index["items"] = entries
        try JSONSerialization.data(withJSONObject: index).write(to: fixture.fileURL)

        var reopened = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(reopened.load().map(\.title), ["kept"])
    }

    func testUnrecognizedIndexIsMovedAsideAndItsBlobsSurviveLaterSaves() throws {
        let fixture = try makeFixture(maxItems: 10)
        var writer = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        try writer.save([item("kept")])
        var index = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture.fileURL)) as? [String: Any]
        )
        index["version"] = ClipboardHistoryPersistence.indexVersion + 1
        let newerData = try JSONSerialization.data(withJSONObject: index)
        try newerData.write(to: fixture.fileURL)

        var reopened = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(reopened.load(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.fileURL.path))
        try reopened.save([item("fresh")])

        let directory = fixture.fileURL.deletingLastPathComponent()
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let backup = try XCTUnwrap(names.first { $0.hasPrefix("\(fixture.fileURL.lastPathComponent).unreadable-") })
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(backup)), newerData)
        XCTAssertEqual(try blobCount(fixture), 2)
    }

    func testCorruptIndexIsMovedAsideInsteadOfOverwritten() throws {
        let fixture = try makeFixture(maxItems: 10)
        let corrupt = Data("{ not json".utf8)
        try corrupt.write(to: fixture.fileURL)

        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(persistence.load(), [])
        try persistence.save([item("fresh")])

        let directory = fixture.fileURL.deletingLastPathComponent()
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let backup = try XCTUnwrap(names.first { $0.hasPrefix("\(fixture.fileURL.lastPathComponent).unreadable-") })
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(backup)), corrupt)
        var reopened = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(reopened.load().map(\.title), ["fresh"])
    }

    // MARK: - Helpers

    private struct Fixture {
        let store: ClipboardHistoryStore
        let fileURL: URL
        let writes: WriteCounter
    }

    private func makeFixture(maxItems: Int, sleeper: RecordingSleeper = RecordingSleeper()) throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipboardHistoryPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        let configuration = ClipboardHistoryConfiguration(
            isEnabled: true,
            maxItems: maxItems,
            maxItemBytes: 1_000_000,
            maxTotalBytes: 64_000_000,
            storageDirectory: directory
        )
        let writes = WriteCounter()
        let store = ClipboardHistoryStore(
            configuration: configuration,
            sleep: { try await sleeper.sleep(for: $0) },
            persistenceWriteObserver: { writes.record($0) }
        )
        return Fixture(store: store, fileURL: configuration.storageURL, writes: writes)
    }

    private func blobCount(_ fixture: Fixture) throws -> Int {
        let directory = ClipboardHistoryPersistence(fileURL: fixture.fileURL).blobDirectoryURL
        guard FileManager.default.fileExists(atPath: directory.path) else { return 0 }
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).count
    }

    private func capture(_ text: String, padding: Int = 0) -> ClipboardPasteboardCapture {
        let body = padding > 0 ? text + String(repeating: "x", count: padding) : text
        return ClipboardPasteboardCapture(
            contents: [
                ClipboardHistoryContent(
                    itemIndex: 0,
                    type: "public.utf8-plain-text",
                    kind: .text,
                    data: Data(body.utf8)
                )
            ],
            sourceBundleIdentifier: nil,
            capturedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func item(
        _ text: String,
        pinned: Bool = false,
        recognizedText: String? = nil,
        padding: Int = 0
    ) -> ClipboardHistoryItem {
        let contents = capture(text, padding: padding).contents
        return ClipboardHistoryItem(
            id: UUID(),
            contents: contents,
            title: text,
            sourceBundleIdentifier: "com.example.source",
            firstCopiedAt: Date(timeIntervalSince1970: 100),
            lastCopiedAt: Date(timeIntervalSince1970: 200),
            numberOfCopies: 2,
            digest: ClipboardHistoryStore.digest(for: contents),
            byteCount: contents.reduce(0) { $0 + $1.data.count },
            kind: .text,
            pinnedAt: pinned ? Date(timeIntervalSince1970: 300) : nil,
            derivedText: nil,
            recognizedText: recognizedText
        )
    }
}

private final class WriteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Int] = []

    var sizes: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    var total: Int {
        sizes.reduce(0, +)
    }

    func record(_ byteCount: Int) {
        lock.lock()
        recorded.append(byteCount)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        recorded.removeAll()
        lock.unlock()
    }
}

private final class RecordingSleeper: Sendable {
    let requests: AsyncStream<Duration>
    private let requestContinuation: AsyncStream<Duration>.Continuation

    init() {
        (requests, requestContinuation) = AsyncStream.makeStream()
    }

    func sleep(for duration: Duration) async throws {
        requestContinuation.yield(duration)
        try await Task.sleep(for: .seconds(3600))
    }
}
