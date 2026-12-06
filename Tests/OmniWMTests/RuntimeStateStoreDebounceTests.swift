// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
final class RuntimeStateStoreDebounceTests: XCTestCase {
    func testSetterCallsInsideTheDelayShareOneWrite() async throws {
        let gate = SleepGate()
        let delays = Mutex<[Duration]>([])
        let calls = Mutex<[String?]>([])
        let store = RuntimeStateStore(
            directory: makeDirectory(),
            debounce: SaveDebounce(delay: .seconds(2)) { delay in
                delays.withLock { $0.append(delay) }
                await gate.wait()
            }
        ) { state, url in
            calls.withLock { $0.append(state.updaterSkippedReleaseTag) }
            try RuntimeStateStore.writeState(state, to: url)
        }
        for index in 0 ..< 50 {
            store.updaterSkippedReleaseTag = "tag-\(index)"
        }
        XCTAssertEqual(calls.withLock { $0 }, [])

        await gate.open()
        await store.waitForPendingSave()

        XCTAssertEqual(calls.withLock { $0 }, ["tag-49"])
        XCTAssertEqual(delays.withLock { $0 }, [.seconds(2)])
        XCTAssertEqual(store.writeCounter.totalWrites, 1)
    }

    func testIdenticalStateIsNotWrittenAgain() async throws {
        let calls = Mutex<Int>(0)
        let store = RuntimeStateStore(directory: makeDirectory(), debounce: .immediate) { state, url in
            calls.withLock { $0 += 1 }
            try RuntimeStateStore.writeState(state, to: url)
        }
        store.updaterSkippedReleaseTag = "same"
        await store.waitForPendingSave()
        XCTAssertEqual(calls.withLock { $0 }, 1)

        store.updaterSkippedReleaseTag = "other"
        store.updaterSkippedReleaseTag = "same"
        await store.waitForPendingSave()
        store.flushNow()

        XCTAssertEqual(calls.withLock { $0 }, 1)
        XCTAssertEqual(store.writeCounter.totalWrites, 1)
    }

    func testStateEqualToTheFileOnDiskIsNotRewritten() async throws {
        let directory = makeDirectory()
        let seed = RuntimeStateStore(directory: directory, deferSaves: false)
        seed.updaterSkippedReleaseTag = "kept"
        let calls = Mutex<Int>(0)
        let store = RuntimeStateStore(directory: directory, debounce: .immediate) { state, url in
            calls.withLock { $0 += 1 }
            try RuntimeStateStore.writeState(state, to: url)
        }

        store.scheduleSave()
        await store.waitForPendingSave()
        store.flushNow()

        XCTAssertEqual(calls.withLock { $0 }, 0)
        XCTAssertEqual(store.updaterSkippedReleaseTag, "kept")
    }

    func testFlushNowWritesPendingStateBeforeTheDelayEnds() async throws {
        let gate = SleepGate()
        let calls = Mutex<[String?]>([])
        let store = RuntimeStateStore(
            directory: makeDirectory(),
            debounce: SaveDebounce(delay: .seconds(2)) { _ in await gate.wait() }
        ) { state, url in
            calls.withLock { $0.append(state.updaterSkippedReleaseTag) }
            try RuntimeStateStore.writeState(state, to: url)
        }
        store.updaterSkippedReleaseTag = "quit"
        XCTAssertEqual(calls.withLock { $0 }, [])

        store.flushNow()
        XCTAssertEqual(calls.withLock { $0 }, ["quit"])
        XCTAssertEqual(try persistedState(store).updaterSkippedReleaseTag, "quit")

        await gate.open()
        await store.waitForPendingSave()
        XCTAssertEqual(calls.withLock { $0 }, ["quit"])
    }

    func testSleepNotificationFlushesPendingState() async throws {
        let gate = SleepGate()
        let (written, continuation) = AsyncStream<Void>.makeStream()
        var writes = written.makeAsyncIterator()
        let store = RuntimeStateStore(
            directory: makeDirectory(),
            debounce: SaveDebounce(delay: .seconds(2)) { _ in await gate.wait() }
        ) { state, url in
            try RuntimeStateStore.writeState(state, to: url)
            continuation.yield(())
        }
        let center = NotificationCenter()
        let observer = store.flushOnSystemSleep(center: center)
        defer {
            center.removeObserver(observer)
            continuation.finish()
        }
        store.updaterSkippedReleaseTag = "sleep"

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        _ = await writes.next()

        XCTAssertEqual(try persistedState(store).updaterSkippedReleaseTag, "sleep")
        await gate.open()
        await store.waitForPendingSave()
    }

    func testWriteCounterReportsOnlyTheLastMinute() {
        let counter = PersistenceWriteCounter()
        let start = ContinuousClock.now
        counter.record(at: start)
        counter.record(at: start + .seconds(30))
        counter.record(at: start + .seconds(70))

        XCTAssertEqual(counter.totalWrites, 3)
        XCTAssertEqual(counter.writesInLastMinute(at: start + .seconds(70)), 2)
        XCTAssertEqual(counter.writesInLastMinute(at: start + .seconds(200)), 0)
    }

    private func makeDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RuntimeStateStoreDebounceTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func persistedState(_ store: RuntimeStateStore) throws -> RuntimeState {
        try JSONDecoder().decode(RuntimeState.self, from: Data(contentsOf: store.fileURL))
    }
}

extension SaveDebounce {
    // Waits for nothing, so a deferred save runs on the next scheduler turn.
    static let immediate = SaveDebounce(delay: .zero, sleep: { _ in })
}

// A fake clock: every sleeper waits until the test opens the gate.
actor SleepGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}
