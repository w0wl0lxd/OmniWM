// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
private final class ExportBuilder {
    private(set) var count = 0
    let export: SettingsExport

    init(_ export: SettingsExport) {
        self.export = export
    }

    func build() -> SettingsExport {
        count += 1
        return export
    }
}

@MainActor
private final class PersistenceHolder {
    var persistence: SettingsFilePersistence?
    var builder: ExportBuilder?
}

@MainActor
final class SettingsFileSaveDebounceTests: XCTestCase {
    func testBurstOfChangesBuildsOneExportAndWritesOnce() async throws {
        let gate = SleepGate()
        let persistence = makePersistence(debounce: SaveDebounce(delay: .milliseconds(150)) { _ in await gate.wait() })
        _ = persistence.loadOutcome()
        let baseline = persistence.writeCounter.totalWrites
        let builder = ExportBuilder(changedExport())

        for _ in 0 ..< 100 {
            persistence.scheduleSave(builder.build())
        }
        XCTAssertEqual(builder.count, 0)
        XCTAssertEqual(persistence.writeCounter.totalWrites, baseline)

        await gate.open()
        await persistence.waitForPendingSave()

        XCTAssertEqual(builder.count, 1)
        XCTAssertEqual(persistence.writeCounter.totalWrites, baseline + 1)
        XCTAssertEqual(try SettingsTOMLCodec.decode(Data(contentsOf: persistence.fileURL)), builder.export)
    }

    func testFlushNowWritesPendingExportBeforeTheDelayEnds() async throws {
        let gate = SleepGate()
        let persistence = makePersistence(debounce: SaveDebounce(delay: .milliseconds(150)) { _ in await gate.wait() })
        _ = persistence.loadOutcome()
        let builder = ExportBuilder(changedExport())

        persistence.scheduleSave(builder.build())
        XCTAssertEqual(builder.count, 0)
        persistence.flushNow()

        XCTAssertEqual(builder.count, 1)
        XCTAssertEqual(try SettingsTOMLCodec.decode(Data(contentsOf: persistence.fileURL)), builder.export)

        await gate.open()
        await persistence.waitForPendingSave()
        XCTAssertEqual(builder.count, 1)
    }

    func testSteadyStreamOfChangesStillFlushesAfterTheRestartLimit() async throws {
        let holder = PersistenceHolder()
        let sleeps = Mutex(0)
        let persistence = makePersistence(debounce: SaveDebounce(delay: .milliseconds(150)) { _ in
            sleeps.withLock { $0 += 1 }
            await MainActor.run { [holder] in
                guard let persistence = holder.persistence, let builder = holder.builder else { return }
                persistence.scheduleSave(builder.build())
            }
        })
        let builder = ExportBuilder(changedExport())
        holder.persistence = persistence
        holder.builder = builder
        _ = persistence.loadOutcome()

        persistence.scheduleSave(builder.build())
        await persistence.waitForPendingSave()

        XCTAssertLessThanOrEqual(sleeps.withLock { $0 }, 10)
        XCTAssertEqual(try SettingsTOMLCodec.decode(Data(contentsOf: persistence.fileURL)), builder.export)
    }

    func testHundredSettingMutationsInOneBurstWriteOnce() async throws {
        let gate = SleepGate()
        let root = makeRoot()
        let persistence = SettingsFilePersistence(
            directory: root.appendingPathComponent("config", isDirectory: true),
            startWatching: false,
            deferSaves: true,
            debounce: SaveDebounce(delay: .milliseconds(150)) { _ in await gate.wait() }
        )
        let settings = SettingsStore(
            persistence: persistence,
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: true
        )
        let baseline = persistence.writeCounter.totalWrites

        for index in 0 ..< 100 {
            settings.gaps.size = Double(index % 40 + 1)
        }
        settings.gaps.size = 37
        XCTAssertEqual(persistence.writeCounter.totalWrites, baseline)

        await gate.open()
        await persistence.waitForPendingSave()

        let passes = persistence.writeCounter.totalWrites - baseline
        XCTAssertGreaterThanOrEqual(passes, 1)
        XCTAssertLessThanOrEqual(passes, 2)
        XCTAssertEqual(try SettingsTOMLCodec.decode(Data(contentsOf: persistence.fileURL)).gaps.size, 37)
    }

    private func changedExport() -> SettingsExport {
        var export = SettingsExport.defaults()
        export.hotkeysEnabled.toggle()
        return export
    }

    private func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsFileSaveDebounceTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makePersistence(debounce: SaveDebounce) -> SettingsFilePersistence {
        SettingsFilePersistence(
            directory: makeRoot().appendingPathComponent("config", isDirectory: true),
            startWatching: false,
            deferSaves: true,
            debounce: debounce
        )
    }
}
