// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
private final class Counter {
    var value = 0
    func increment() {
        value += 1
    }
}

@MainActor
private final class StoreBox {
    weak var store: PersistedRestoreCatalogStore?
    var injected = false
}

@MainActor
final class PersistedRestoreCatalogStoreThrottleTests: XCTestCase {
    private static let spinnerFrames = ["\u{280B}", "\u{2819}", "\u{2839}", "\u{2838}", "\u{283C}", "\u{2834}"]

    func testSpinnerOnlyTitleChangesProduceTheSameKey() throws {
        let keys = try Self.spinnerFrames.map { frame in
            try XCTUnwrap(PersistedWindowRestoreKey(metadata: Self.metadata(title: "\(frame) Implement approved plan")))
        }

        XCTAssertEqual(Set(keys).count, 1)
        XCTAssertEqual(keys.first?.title, "Implement approved plan")
    }

    func testNonSpinnerTitleChangesStayDistinct() throws {
        let first = try XCTUnwrap(PersistedWindowRestoreKey(metadata: Self.metadata(title: "\u{280B} Plan A")))
        let second = try XCTUnwrap(PersistedWindowRestoreKey(metadata: Self.metadata(title: "\u{280B} Plan B")))

        XCTAssertNotEqual(first, second)
    }

    func testSpinnerPrefixedLiveTitleMatchesNormalizedStoredKey() throws {
        let key = try XCTUnwrap(PersistedWindowRestoreKey(metadata: Self.metadata(title: "\u{2807} Fix and merge")))

        XCTAssertEqual(key.title, "Fix and merge")
        XCTAssertTrue(key.matches(Self.metadata(title: "\u{2819} Fix and merge")))
        XCTAssertTrue(key.matches(Self.metadata(title: "Fix and merge")))
        XCTAssertFalse(key.matches(Self.metadata(title: "\u{2819} Something else")))
    }

    func testLegacyPersistedSpinnerTitleIsNormalizedOnDecode() throws {
        let key = try XCTUnwrap(PersistedWindowRestoreKey(metadata: Self.metadata(title: "Fix and merge")))
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(key), encoding: .utf8))
        let legacyJSON = json.replacingOccurrences(of: "\"Fix and merge\"", with: "\"\u{280F} Fix and merge\"")
        XCTAssertNotEqual(json, legacyJSON)

        let decoded = try JSONDecoder().decode(PersistedWindowRestoreKey.self, from: Data(legacyJSON.utf8))

        XCTAssertEqual(decoded, key)
        XCTAssertTrue(decoded.matches(Self.metadata(title: "\u{2826} Fix and merge")))
    }

    func testSpinnerOnlyTitleKeepsItsTrimmedTextInsteadOfBecomingAWildcard() throws {
        let key = try XCTUnwrap(PersistedWindowRestoreKey(metadata: Self.metadata(title: "\u{280B}")))

        XCTAssertEqual(key.title, "\u{280B}")
        XCTAssertTrue(key.matches(Self.metadata(title: "\u{280B}")))
        XCTAssertFalse(key.matches(Self.metadata(title: "Other")))
    }

    func testOnlyMetadataNotePlanIsClassifiedAsMetadataOnly() {
        let workspaceId = UUID()
        var metadataOnly = ActionPlan()
        metadataOnly.notes = ["managed_replacement_metadata_changed"]
        XCTAssertTrue(metadataOnly.isManagedReplacementMetadataOnly)

        var reducedMetadata = metadataOnly
        reducedMetadata.observedState = .initial(workspaceId: workspaceId, monitorId: nil)
        reducedMetadata.desiredState = .initial(workspaceId: workspaceId, monitorId: nil, disposition: .tiling)
        XCTAssertTrue(reducedMetadata.isManagedReplacementMetadataOnly)

        var withLifecycle = reducedMetadata
        withLifecycle.lifecyclePhase = .tiled
        XCTAssertFalse(withLifecycle.isManagedReplacementMetadataOnly)

        var otherNote = ActionPlan()
        otherNote.notes = ["layout_op=move"]
        XCTAssertFalse(otherNote.isManagedReplacementMetadataOnly)

        var extraNote = reducedMetadata
        extraNote.notes.append("layout_op=move")
        XCTAssertFalse(extraNote.isManagedReplacementMetadataOnly)

        XCTAssertFalse(ActionPlan().isManagedReplacementMetadataOnly)
    }

    func testDeferredChangeDuringUrgentBuildKeepsTheShortDelay() async throws {
        let saves = Counter()
        let box = StoreBox()
        let store = PersistedRestoreCatalogStore(
            bootCatalog: .empty,
            immediateSaveDelayNanoseconds: 10_000_000,
            deferredSaveDelayNanoseconds: 30_000_000_000,
            buildSnapshot: {
                if !box.injected {
                    box.injected = true
                    box.store?.scheduleDeferredSave()
                }
                return RestoreCatalogBuildSnapshot(entries: [])
            },
            save: { _ in saves.increment() }
        )
        box.store = store

        store.scheduleSave()

        try await waitUntil { saves.value == 1 }
    }

    func testDeferredSavesCoalesceIntoOneTrailingSave() async throws {
        let saves = Counter()
        let store = makeStore(deferredDelay: 300_000_000) { saves.increment() }

        for _ in 0 ..< 100 {
            store.scheduleDeferredSave()
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(saves.value, 0)

        try await waitUntil { saves.value == 1 }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(saves.value, 1)
    }

    func testImmediateSaveStillFiresQuicklyWhileDeferredSaveIsPending() async throws {
        let saves = Counter()
        let store = makeStore(deferredDelay: 30_000_000_000) { saves.increment() }

        store.scheduleDeferredSave()
        store.scheduleSave()

        try await waitUntil { saves.value == 1 }
    }

    func testImmediateSaveAloneUsesTheShortDelay() async throws {
        let saves = Counter()
        let store = makeStore(deferredDelay: 30_000_000_000) { saves.increment() }

        store.scheduleSave()

        try await waitUntil { saves.value == 1 }
    }

    func testFlushNowPersistsLatestStateAndCancelsPendingDeferredSave() async throws {
        let saves = Counter()
        let snapshots = Counter()
        let store = PersistedRestoreCatalogStore(
            bootCatalog: .empty,
            immediateSaveDelayNanoseconds: 10_000_000,
            deferredSaveDelayNanoseconds: 200_000_000,
            buildSnapshot: {
                snapshots.increment()
                return RestoreCatalogBuildSnapshot(entries: [])
            },
            save: { _ in saves.increment() }
        )

        store.scheduleDeferredSave()
        store.flushNow()

        XCTAssertEqual(saves.value, 1)
        XCTAssertEqual(snapshots.value, 1)

        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(saves.value, 1)
    }

    private func makeStore(
        deferredDelay: UInt64,
        onSave: @escaping @MainActor () -> Void
    ) -> PersistedRestoreCatalogStore {
        PersistedRestoreCatalogStore(
            bootCatalog: .empty,
            immediateSaveDelayNanoseconds: 10_000_000,
            deferredSaveDelayNanoseconds: deferredDelay,
            buildSnapshot: { RestoreCatalogBuildSnapshot(entries: []) },
            save: { _ in onSave() }
        )
    }

    private func waitUntil(
        timeoutSeconds: Double = 5,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private static func metadata(title: String?) -> ManagedReplacementMetadata {
        ManagedReplacementMetadata(
            bundleId: "net.kovidgoyal.kitty",
            workspaceId: UUID(),
            mode: .tiling,
            role: nil,
            subrole: nil,
            title: title,
            windowLevel: 0,
            parentWindowId: nil,
            frame: nil
        )
    }
}
