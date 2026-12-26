// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class ClipboardHistoryPersistenceTests: XCTestCase {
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
        XCTAssertNotNil(afterUse)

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
        XCTAssertEqual(try persistence.load().map(\.title), ["first", "second"])
    }

    func testForkBlobIndexSurvivesLoadAndMigratesOnSave() throws {
        let fixture = try makeFixture(maxItems: 10)
        let items = [item("one", pinned: true), item("two", recognizedText: "scanned"), item("three", padding: 5000)]
        let blobs = try writeBlobHistory(items, to: fixture.fileURL)
        let original = try Data(contentsOf: fixture.fileURL)
        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(try persistence.load(), items)
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), original)
        for entry in items {
            let data = try Data(contentsOf: blobs.appendingPathComponent("\(entry.digest).json"))
            XCTAssertEqual(try JSONDecoder().decode([ClipboardHistoryContent].self, from: data), entry.contents)
        }

        try persistence.save(items)
        let saved = try Data(contentsOf: fixture.fileURL)
        XCTAssertEqual(saved.first, UInt8(ascii: "["))
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobs.path))
        var reopened = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(try reopened.load(), items)
    }

    func testFailedSaveKeepsTheOldIndexAndBlobs() throws {
        let fixture = try makeFixture(maxItems: 10)
        let items = [item("large", padding: 5000)]
        let blobs = try writeBlobHistory(items, to: fixture.fileURL)
        let original = try Data(contentsOf: fixture.fileURL)
        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(try persistence.load(), items)
        let blocker = blobs.deletingLastPathComponent().appendingPathComponent("clipboard-history-items")
        try Data().write(to: blocker)
        XCTAssertThrowsError(try persistence.save(items))
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), original)
        var reopened = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(try reopened.load(), items)
    }

    func testInvalidDigestOrMissingBlobDropsOnlyTheAffectedEntry() throws {
        let fixture = try makeFixture(maxItems: 10)
        let kept = item("kept")
        let missing = item("missing")
        var unsafe = item("unsafe")
        let blobs = try writeBlobHistory([kept, missing, unsafe], to: fixture.fileURL)
        let path = blobs.appendingPathComponent("\(unsafe.digest).json")
        let sibling = blobs.deletingLastPathComponent().appendingPathComponent("sibling.json")
        try FileManager.default.moveItem(at: path, to: sibling)
        try FileManager.default.removeItem(at: blobs.appendingPathComponent("\(missing.digest).json"))
        unsafe.digest = "../sibling"
        try writeIndex([kept, missing, unsafe], to: fixture.fileURL)
        var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
        XCTAssertEqual(try persistence.load(), [kept])
    }

    func testUnknownAndCorruptIndexesFailWithoutChangingTheFile() throws {
        let fixture = try makeFixture(maxItems: 10)
        for bytes in [Data(#"{"version":3,"items":[]}"#.utf8), Data("{".utf8)] {
            try bytes.write(to: fixture.fileURL)
            var persistence = ClipboardHistoryPersistence(fileURL: fixture.fileURL)
            XCTAssertThrowsError(try persistence.load())
            XCTAssertEqual(try Data(contentsOf: fixture.fileURL), bytes)
        }
    }

    private func writeBlobHistory(_ items: [ClipboardHistoryItem], to url: URL) throws -> URL {
        let blobs = url.deletingLastPathComponent().appendingPathComponent("clipboard-history-blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        for entry in items {
            try JSONEncoder().encode(entry.contents).write(to: blobs.appendingPathComponent("\(entry.digest).json"))
        }
        try writeIndex(items, to: url)
        return blobs
    }

    private func writeIndex(_ items: [ClipboardHistoryItem], to url: URL) throws {
        let rows = try items.map { entry in
            let data = try JSONEncoder().encode(entry)
            var row = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            row.removeValue(forKey: "contents")
            return row
        }
        let index: [String: Any] = ["version": 2, "items": rows]
        try JSONSerialization.data(withJSONObject: index).write(to: url)
    }

    // MARK: - Helpers

    private struct Fixture {
        let store: ClipboardHistoryStore
        let fileURL: URL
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
        let store = ClipboardHistoryStore(
            configuration: configuration,
            sleep: { try await sleeper.sleep(for: $0) }
        )
        return Fixture(store: store, fileURL: configuration.storageURL)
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
