// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
private final class WorkspaceNames {
    var names: [String] = []
}

@MainActor
final class DynamicHotkeyCacheTests: XCTestCase {
    func testUnchangedInputsReuseTheReconciledList() {
        let settings = makeSettingsStore()
        let live = WorkspaceNames()
        settings.liveWorkspaceNamesForHotkeys = { live.names }
        let bindings = HotkeyBindingRegistry.defaults()

        let first = settings.withDynamicHotkeys(bindings)
        XCTAssertEqual(settings.withDynamicHotkeys(bindings), first)

        // An empty cached result proves that the second call did not reconcile again.
        settings.lastDynamicHotkeys?.result = []
        XCTAssertTrue(settings.withDynamicHotkeys(bindings).isEmpty)
    }

    func testChangedWorkspaceNamesReconcileAgain() {
        let settings = makeSettingsStore()
        let live = WorkspaceNames()
        settings.liveWorkspaceNamesForHotkeys = { live.names }
        let bindings = HotkeyBindingRegistry.defaults()
        let first = settings.withDynamicHotkeys(bindings)
        settings.lastDynamicHotkeys?.result = []

        live.names = ["57"]
        let second = settings.withDynamicHotkeys(bindings)

        XCTAssertFalse(second.isEmpty)
        XCTAssertGreaterThan(second.count, first.count)
    }

    func testChangedBindingsReconcileAgain() {
        let settings = makeSettingsStore()
        let bindings = HotkeyBindingRegistry.defaults()
        _ = settings.withDynamicHotkeys(bindings)
        settings.lastDynamicHotkeys?.result = []

        let result = settings.withDynamicHotkeys(Array(bindings.dropLast()))

        XCTAssertFalse(result.isEmpty)
    }

    private func makeSettingsStore() -> SettingsStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DynamicHotkeyCacheTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
    }
}
