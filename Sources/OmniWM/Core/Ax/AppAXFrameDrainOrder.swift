// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct AXFrameMovementRank: Comparable {
    private enum Direction: Int {
        case left
        case right
        case up
        case down
        case still
    }

    private let direction: Direction
    private let distanceBehindLeader: CGFloat

    init(from start: CGRect?, to target: CGRect) {
        let deltaX = start.map { target.minX - $0.minX } ?? 0
        let deltaY = start.map { target.maxY - $0.maxY } ?? 0
        guard max(abs(deltaX), abs(deltaY)) > 0.5 else {
            direction = .still
            distanceBehindLeader = 0
            return
        }
        if abs(deltaX) >= abs(deltaY) {
            direction = deltaX < 0 ? .left : .right
            distanceBehindLeader = deltaX < 0 ? target.minX : -target.maxX
        } else {
            direction = deltaY > 0 ? .up : .down
            distanceBehindLeader = deltaY > 0 ? -target.maxY : target.minY
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.direction.rawValue, lhs.distanceBehindLeader) < (rhs.direction.rawValue, rhs.distanceBehindLeader)
    }
}

struct AppAXFrameDrainOrder {
    private struct Record {
        var servedDrainId: UInt64 = 0
        var servedFrame: CGRect?
        var wasSkipped = false
    }

    private struct SortKey: Comparable {
        let skippedSince: UInt64
        let movement: AXFrameMovementRank
        let served: UInt64
        let submissionId: UInt64
        let index: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.skippedSince, lhs.movement, lhs.served, lhs.submissionId, lhs.index)
                < (rhs.skippedSince, rhs.movement, rhs.served, rhs.submissionId, rhs.index)
        }
    }

    private var recordsByWindowId: [Int: Record] = [:]
    private var liveWindowIdByDrainedWindowId: [Int: Int] = [:]
    private var finishedDrainId: UInt64 = 0

    mutating func noteStarted(_ items: [AppAXFrameMailbox.Item]) {
        liveWindowIdByDrainedWindowId.removeAll(keepingCapacity: true)
        for item in items {
            liveWindowIdByDrainedWindowId[item.request.windowId] = item.request.windowId
        }
    }

    mutating func noteFinished(windowId: Int, drainId: UInt64, result: AXFrameApplyResult) {
        finishedDrainId = drainId
        guard let liveWindowId = liveWindowIdByDrainedWindowId[windowId] else { return }
        let reason = result.writeResult.failureReason
        guard result.didAttemptWrite || (reason != .cancelled && reason != .timedOut) else {
            recordsByWindowId[liveWindowId, default: Record()].wasSkipped = true
            return
        }
        recordsByWindowId[liveWindowId] = Record(
            servedDrainId: drainId,
            servedFrame: result.didAttemptWrite ? result.targetFrame : nil
        )
    }

    mutating func move(from oldWindowId: Int, to newWindowId: Int) {
        guard oldWindowId != newWindowId else { return }
        liveWindowIdByDrainedWindowId = liveWindowIdByDrainedWindowId.mapValues {
            $0 == oldWindowId ? newWindowId : $0
        }
        guard let record = recordsByWindowId.removeValue(forKey: oldWindowId) else { return }
        recordsByWindowId[newWindowId] = record
    }

    mutating func remove(_ windowId: Int) {
        recordsByWindowId.removeValue(forKey: windowId)
        liveWindowIdByDrainedWindowId = liveWindowIdByDrainedWindowId.filter { $0.value != windowId }
    }

    mutating func retainOnly(_ windowIds: Set<Int>) {
        recordsByWindowId = recordsByWindowId.filter { windowIds.contains($0.key) }
        liveWindowIdByDrainedWindowId = liveWindowIdByDrainedWindowId.filter { windowIds.contains($0.value) }
    }

    mutating func removeAll() {
        recordsByWindowId.removeAll(keepingCapacity: false)
        liveWindowIdByDrainedWindowId.removeAll(keepingCapacity: false)
    }

    func ordered(_ items: [AppAXFrameMailbox.Item]) -> [AppAXFrameMailbox.Item] {
        guard items.count > 1 else { return items }
        return items
            .map { (key: sortKey(for: $0), item: $0) }
            .sorted { $0.key < $1.key }
            .map(\.item)
    }

    private func sortKey(for item: AppAXFrameMailbox.Item) -> SortKey {
        let request = item.request
        let record = recordsByWindowId[request.windowId] ?? Record()
        let wasJustServed = record.servedFrame != nil && record.servedDrainId == finishedDrainId
        return SortKey(
            skippedSince: record.wasSkipped ? record.servedDrainId : .max,
            movement: AXFrameMovementRank(
                from: wasJustServed ? record.servedFrame : request.currentFrameHint,
                to: request.frame
            ),
            served: record.servedDrainId,
            submissionId: item.submissionId,
            index: item.index
        )
    }
}
