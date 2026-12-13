// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import Synchronization

// The delay before a deferred save runs, and the sleep that waits it out.
// Tests replace the sleep so that no test depends on wall-clock time.
struct SaveDebounce: Sendable {
    let delay: Duration
    let sleep: @Sendable (Duration) async throws -> Void

    init(
        delay: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.delay = delay
        self.sleep = sleep
    }

    // Disk writes of the runtime state coalesce for 2 s (macOS reports 24 KB/s sustained as excessive).
    static let runtimeState = SaveDebounce(delay: .seconds(2))
    // Settings saves coalesce for 150 ms so a slider drag encodes the tree once, after the drag.
    static let settings = SaveDebounce(delay: .milliseconds(150))
}

// Counts completed disk writes so Diagnostics and tests can observe the write rate.
final class PersistenceWriteCounter: Sendable {
    static let window: Duration = .seconds(60)

    private struct Storage {
        var total = 0
        var recent: [ContinuousClock.Instant] = []
    }

    private let storage = Mutex(Storage())

    func record(at now: ContinuousClock.Instant = .now) {
        storage.withLock { storage in
            storage.total += 1
            storage.recent.append(now)
            Self.prune(&storage, now: now)
        }
    }

    var totalWrites: Int {
        storage.withLock { $0.total }
    }

    func writesInLastMinute(at now: ContinuousClock.Instant = .now) -> Int {
        storage.withLock { storage in
            Self.prune(&storage, now: now)
            return storage.recent.count
        }
    }

    private static func prune(_ storage: inout Storage, now: ContinuousClock.Instant) {
        let cutoff = now - window
        let stale = storage.recent.prefix { $0 < cutoff }.count
        if stale > 0 { storage.recent.removeFirst(stale) }
    }
}
