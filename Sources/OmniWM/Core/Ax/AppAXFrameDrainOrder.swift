// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

struct AppAXFrameDrainOrder {
    private var lastServedDrainIdByWindowId: [Int: UInt64] = [:]
    private var liveWindowIdByDrainedWindowId: [Int: Int] = [:]

    mutating func noteStarted(_ items: [AppAXFrameMailbox.Item]) {
        liveWindowIdByDrainedWindowId.removeAll(keepingCapacity: true)
        for item in items {
            liveWindowIdByDrainedWindowId[item.request.windowId] = item.request.windowId
        }
    }

    mutating func noteFinished(windowId: Int, drainId: UInt64, result: AXFrameApplyResult) {
        let reason = result.writeResult.failureReason
        guard result.didAttemptWrite || (reason != .cancelled && reason != .timedOut) else { return }
        guard let liveWindowId = liveWindowIdByDrainedWindowId[windowId] else { return }
        lastServedDrainIdByWindowId[liveWindowId] = drainId
    }

    mutating func move(from oldWindowId: Int, to newWindowId: Int) {
        guard oldWindowId != newWindowId else { return }
        liveWindowIdByDrainedWindowId = liveWindowIdByDrainedWindowId.mapValues {
            $0 == oldWindowId ? newWindowId : $0
        }
        guard let served = lastServedDrainIdByWindowId.removeValue(forKey: oldWindowId) else { return }
        lastServedDrainIdByWindowId[newWindowId] = served
    }

    mutating func remove(_ windowId: Int) {
        lastServedDrainIdByWindowId.removeValue(forKey: windowId)
        liveWindowIdByDrainedWindowId = liveWindowIdByDrainedWindowId.filter { $0.value != windowId }
    }

    mutating func retainOnly(_ windowIds: Set<Int>) {
        lastServedDrainIdByWindowId = lastServedDrainIdByWindowId.filter { windowIds.contains($0.key) }
        liveWindowIdByDrainedWindowId = liveWindowIdByDrainedWindowId.filter { windowIds.contains($0.value) }
    }

    mutating func removeAll() {
        lastServedDrainIdByWindowId.removeAll(keepingCapacity: false)
        liveWindowIdByDrainedWindowId.removeAll(keepingCapacity: false)
    }

    func longestWaitingFirst(_ items: [AppAXFrameMailbox.Item]) -> [AppAXFrameMailbox.Item] {
        guard items.count > 1 else { return items }
        return items
            .map { (served: lastServedDrainIdByWindowId[$0.request.windowId] ?? 0, item: $0) }
            .sorted {
                ($0.served, $0.item.submissionId, $0.item.index) < ($1.served, $1.item.submissionId, $1.item.index)
            }
            .map(\.item)
    }
}
