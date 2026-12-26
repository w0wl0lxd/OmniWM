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
    private enum Previous {
        case wrote(CGRect)
        case skipped
    }

    private var previous: [Int: Previous] = [:]
    private(set) var timedOutWindowIds: [Int] = []
    // Only allocate this table when window identities change during a drain.
    private var liveIds: [Int: Int]?

    mutating func track(_ drain: AppAXFrameMailbox.Drain?) {
        guard let drain, liveIds == nil else { return }
        var ids: [Int: Int] = [:]
        for item in drain.items {
            ids[item.request.windowId] = item.request.windowId
        }
        liveIds = ids
    }

    mutating func finish(_ results: [AXFrameApplyResult], trackMovement: Bool) {
        defer { liveIds = nil }
        previous.removeAll(keepingCapacity: true)
        for result in results {
            let id: Int
            if let liveIds {
                guard let current = liveIds[result.windowId] else { continue }
                id = current
            } else {
                id = result.windowId
            }
            if trackMovement {
                let reason = result.writeResult.failureReason
                if result.didAttemptWrite {
                    previous[id] = .wrote(result.targetFrame)
                } else if reason == .cancelled || reason == .timedOut {
                    previous[id] = .skipped
                }
            }
            guard let attempt = result.attemptedWriteResult else { continue }
            timedOutWindowIds.removeAll { $0 == id }
            if attempt.failureReason == .timedOut { timedOutWindowIds.append(id) }
        }
    }

    mutating func move(from oldId: Int, to newId: Int) {
        guard oldId != newId else { return }
        previous[newId] = previous.removeValue(forKey: oldId)
        timedOutWindowIds.removeAll { $0 == newId }
        if let index = timedOutWindowIds.firstIndex(of: oldId) {
            timedOutWindowIds[index] = newId
        }
        liveIds = liveIds?.mapValues { $0 == oldId ? newId : $0 }
    }

    mutating func remove(_ id: Int) {
        previous.removeValue(forKey: id)
        timedOutWindowIds.removeAll { $0 == id }
        liveIds = liveIds?.filter { $0.value != id }
    }

    mutating func retainOnly(_ ids: Set<Int>) {
        previous = previous.filter { ids.contains($0.key) }
        timedOutWindowIds.removeAll { !ids.contains($0) }
        liveIds = liveIds?.filter { ids.contains($0.value) }
    }

    func sortMovingWindows(_ items: inout [AppAXFrameMailbox.Item]) {
        guard items.count > 1 else { return }
        items.sort { rank($0) < rank($1) }
    }

    private struct SortKey: Comparable {
        let priority: Int
        let movement: AXFrameMovementRank
        let submissionId: UInt64
        let index: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.priority, lhs.movement, lhs.submissionId, lhs.index)
                < (rhs.priority, rhs.movement, rhs.submissionId, rhs.index)
        }
    }

    // A pending sample can still refer to the settled frame after the strip reverses.
    // Start from the previous drain's target and give skipped windows a turn first.
    private func rank(_ item: AppAXFrameMailbox.Item) -> SortKey {
        let request = item.request
        let start: CGRect?
        let priority: Int
        switch previous[request.windowId] {
        case let .wrote(frame):
            start = frame
            priority = 1
        case .skipped:
            start = request.currentFrameHint
            priority = 0
        case nil:
            start = request.currentFrameHint
            priority = 1
        }
        return SortKey(
            priority: priority, movement: AXFrameMovementRank(from: start, to: request.frame),
            submissionId: item.submissionId, index: item.index
        )
    }
}
