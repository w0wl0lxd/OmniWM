// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
import Synchronization

// Leading plus trailing throttle for AX title notifications, keyed by observer and element. The
// first notification of a burst goes through at once. Later ones inside the interval collapse into
// one trailing delivery, so a title-churning window costs two AX round trips per interval, not one
// per notification. The caller passes the clock, which keeps the policy testable without waiting.
final class AXTitleEventThrottle: Sendable {
    static let defaultIntervalNanoseconds: UInt64 = 250_000_000
    static let pruneThreshold = 128
    static let staleAfterNanoseconds: UInt64 = 5_000_000_000

    struct Key: Hashable, Sendable {
        let observerKey: UInt
        let elementHash: CFHashCode
    }

    enum Admission: Equatable {
        case deliverNow
        case armTimer(afterNanoseconds: UInt64)
        case coalesced
    }

    private struct PendingElement: @unchecked Sendable {
        let value: AXUIElement
    }

    private struct Entry {
        var element: PendingElement
        var lastDeliveryNanoseconds: UInt64
        var pending: PendingElement?
        var timerArmed = false
    }

    private let entries = Mutex<[Key: Entry]>([:])
    let intervalNanoseconds: UInt64

    init(intervalNanoseconds: UInt64 = AXTitleEventThrottle.defaultIntervalNanoseconds) {
        self.intervalNanoseconds = intervalNanoseconds
    }

    static func key(observerKey: UInt, element: AXUIElement) -> Key {
        Key(observerKey: observerKey, elementHash: CFHash(element))
    }

    var trackedElementCount: Int {
        entries.withLock { $0.count }
    }

    func admit(observerKey: UInt, element: AXUIElement, nowNanoseconds: UInt64) -> Admission {
        let key = Self.key(observerKey: observerKey, element: element)
        return entries.withLock { entries in
            if entries.count >= Self.pruneThreshold {
                Self.prune(&entries, now: nowNanoseconds)
            }
            guard var entry = entries[key] else {
                entries[key] = Entry(element: PendingElement(value: element), lastDeliveryNanoseconds: nowNanoseconds)
                return .deliverNow
            }
            guard CFEqual(entry.element.value, element) else { return .deliverNow }
            let elapsed = nowNanoseconds &- entry.lastDeliveryNanoseconds
            if entry.pending == nil, elapsed >= intervalNanoseconds {
                entry.lastDeliveryNanoseconds = nowNanoseconds
                entries[key] = entry
                return .deliverNow
            }
            entry.pending = PendingElement(value: element)
            // A timer that has not fired well past its interval was lost, for example with a stopped
            // run loop, so the entry arms a new one instead of coalescing for good.
            let timerIsLost = entry.timerArmed && elapsed >= Self.staleAfterNanoseconds
            guard !entry.timerArmed || timerIsLost else {
                entries[key] = entry
                return .coalesced
            }
            entry.timerArmed = true
            entries[key] = entry
            return .armTimer(afterNanoseconds: elapsed >= intervalNanoseconds ? 0 : intervalNanoseconds - elapsed)
        }
    }

    func takePending(key: Key, nowNanoseconds: UInt64) -> AXUIElement? {
        let taken: PendingElement? = entries.withLock { entries in
            guard var entry = entries[key] else { return nil }
            entry.timerArmed = false
            guard let pending = entry.pending else {
                entries[key] = entry
                return nil
            }
            entry.pending = nil
            entry.element = pending
            entry.lastDeliveryNanoseconds = nowNanoseconds
            entries[key] = entry
            return pending
        }
        return taken?.value
    }

    func removeAll(observerKey: UInt) {
        entries.withLock { entries in
            entries = entries.filter { $0.key.observerKey != observerKey }
        }
    }

    private static func prune(_ entries: inout [Key: Entry], now: UInt64) {
        entries = entries.filter { _, entry in
            now &- entry.lastDeliveryNanoseconds < staleAfterNanoseconds
        }
    }
}

let appAXTitleEventThrottle = AXTitleEventThrottle()
