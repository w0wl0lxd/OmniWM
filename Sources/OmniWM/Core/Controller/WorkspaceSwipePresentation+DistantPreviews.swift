// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WorkspaceSwipePresentation {
    struct DistantWarms {
        static let limit = 3
        private static let historyLimit = 8

        private var recent: [WorkspaceDescriptor.ID] = []
        private var previous: WorkspaceDescriptor.ID?
        private var leftAt: [WorkspaceDescriptor.ID: TimeInterval] = [:]
        private var pending: [WorkspaceDescriptor.ID] = []

        var hasPending: Bool {
            !pending.isEmpty
        }

        mutating func visit(
            _ current: WorkspaceDescriptor.ID, previous: WorkspaceDescriptor.ID?,
            adjacent: Set<WorkspaceDescriptor.ID>, occupied: [WorkspaceDescriptor.ID], at time: TimeInterval
        ) {
            if let last = recent.first, last != current { leftAt[last] = time }
            if let previous, previous != self.previous { leftAt[previous] = time }
            self.previous = previous
            let latest = [current] + (previous.map { [$0] } ?? [])
            recent = Array((latest + recent.filter { !latest.contains($0) }).prefix(Self.historyLimit))
            let candidates = recent.filter(occupied.contains) + occupied.filter { !recent.contains($0) }
            pending = Array(candidates.filter { $0 != current && !adjacent.contains($0) }.prefix(Self.limit))
        }

        mutating func next() -> (id: WorkspaceDescriptor.ID, leftAt: TimeInterval?)? {
            guard !pending.isEmpty else { return nil }
            let id = pending.removeFirst()
            return (id, leftAt[id])
        }

        mutating func cancel() {
            pending.removeAll()
        }
    }

    func queueDistantWarms(for preparation: Preparation) {
        let monitorId = preparation.monitor.id
        guard let controller, controller.settings.slideWorkspaceSwitchesUntracked else {
            distantWarms[monitorId] = nil
            return
        }
        let manager = controller.workspaceManager
        distantWarms[monitorId, default: DistantWarms()].visit(
            preparation.source.id,
            previous: manager.previousWorkspace(on: monitorId)?.id,
            adjacent: Set([preparation.previous?.id, preparation.next?.id].compactMap(\.self)),
            occupied: manager.workspaces(on: monitorId).map(\.id).filter(manager.isOccupied),
            at: mediaTimeProvider()
        )
    }

    func scheduleDistantWarm(on monitorId: Monitor.ID) {
        guard distantWarms[monitorId]?.hasPending == true else { return }
        Task { [weak self] in
            await self?.previews[monitorId]?.sourceSnapshotTask?.value
            self?.warmNextDistantWorkspace(on: monitorId)
        }
    }

    private func warmNextDistantWorkspace(on monitorId: Monitor.ID) {
        guard let preview = previews[monitorId], !preview.isWarming else { return }
        guard warmsPreviews, !isBusy(monitorId), let refreshController, let controller,
              !controller.isOverviewOpen(),
              let monitor = controller.workspaceManager.monitor(byId: monitorId)
        else {
            distantWarms[monitorId]?.cancel()
            return
        }
        let frame = controller.workspaceSwipeFrame(for: monitor, scale: refreshController.backingScale(for: monitor))
        while let next = distantWarms[monitorId]?.next() {
            guard controller.workspaceManager.monitor(for: next.id)?.id == monitorId,
                  let workspace = makeWorkspace(next.id, monitor: monitor, active: false)
            else { continue }
            let warmup = preview.warmDistant(
                workspace.items, recapturingBefore: next.leftAt, monitor: monitor, workingFrame: frame
            )
            guard warmup != .refused else {
                distantWarms[monitorId]?.cancel()
                return
            }
            if warmup == .started { return }
        }
    }
}
