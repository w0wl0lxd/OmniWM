// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct WorkspaceBarAutoHideTarget {
    let id: Monitor.ID
    let monitorFrame: CGRect
    let activationRegions: [CGRect]
    let retentionRegions: [CGRect]
    var isVisible: Bool
    var isPinned: Bool

    init(monitor: Monitor, frames: [CGRect], resolved: ResolvedBarSettings, isVisible: Bool, isPinned: Bool) {
        id = monitor.id
        monitorFrame = monitor.frame
        self.isVisible = isVisible
        self.isPinned = isPinned
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)
        let regions = frames.map { geometry.autoHideRegions(frame: $0, monitor: monitor, resolved: resolved) }
        activationRegions = regions.map(\.activation)
        retentionRegions = regions.map(\.retention)
    }

    func activates(_ pointer: CGPoint) -> Bool {
        contains(pointer, in: activationRegions)
    }

    func retains(_ pointer: CGPoint) -> Bool {
        contains(pointer, in: retentionRegions)
    }

    private func contains(_ pointer: CGPoint, in regions: [CGRect]) -> Bool {
        guard (monitorFrame.minX ..< monitorFrame.maxX).contains(pointer.x),
              pointer.y > monitorFrame.minY, pointer.y <= monitorFrame.maxY
        else { return false }
        return regions.contains {
            !$0.isEmpty && ($0.minX ... $0.maxX).contains(pointer.x) && ($0.minY ... $0.maxY).contains(pointer.y)
        }
    }
}

struct WorkspaceBarAutoHideState {
    private(set) var revealed: Set<Monitor.ID> = []
    private(set) var held: Set<Monitor.ID> = []

    func desired(targets: [WorkspaceBarAutoHideTarget], pointer: CGPoint) -> Set<Monitor.ID> {
        var ids = Set<Monitor.ID>()
        for target in targets where reveals(target, pointer: pointer) {
            ids.insert(target.id)
        }
        return ids
    }

    // Kept out of line with early returns: the Swift 6.5-dev (2026-11-01 snapshot) optimizer hit
    // "Erasing block argument that has uses!" in SIL Simplification on the previous filter closure
    // with a short-circuit chain, which broke the Release build of tag w0w-20261207-1.
    @inline(never)
    private func reveals(_ target: WorkspaceBarAutoHideTarget, pointer: CGPoint) -> Bool {
        if target.activates(pointer) { return true }
        if held.contains(target.id) { return true }
        if !revealed.contains(target.id), !target.isVisible { return false }
        if target.isPinned { return true }
        return target.retains(pointer)
    }

    mutating func update(targets: [WorkspaceBarAutoHideTarget], pointer: CGPoint) {
        revealed = desired(targets: targets, pointer: pointer)
    }

    mutating func setRevealed(_ isRevealed: Bool, for id: Monitor.ID) {
        if isRevealed {
            revealed.insert(id)
        } else {
            revealed.remove(id)
        }
    }

    mutating func hold(_ id: Monitor.ID) {
        held.insert(id)
        revealed.insert(id)
    }

    mutating func release(_ id: Monitor.ID) {
        held.remove(id)
    }

    mutating func releaseAll() {
        held = []
    }

    mutating func reset() {
        revealed = []
        held = []
    }
}

struct WorkspaceBarWorkspaceSwitchTracker {
    static let holdMilliseconds: Double = 1000

    private var active: [Monitor.ID: WorkspaceDescriptor.ID] = [:]

    mutating func didSwitch(on id: Monitor.ID, to workspace: WorkspaceDescriptor.ID?) -> Bool {
        guard let workspace else {
            active.removeValue(forKey: id)
            return false
        }
        let previous = active.updateValue(workspace, forKey: id)
        return previous != nil && previous != workspace
    }

    mutating func prune(keeping ids: Set<Monitor.ID>) {
        active = active.filter { ids.contains($0.key) }
    }
}

@MainActor
final class WorkspaceBarAutoHideDelays {
    var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    private(set) var pending: [Monitor.ID: (revealing: Bool, task: Task<Void, Never>)] = [:]

    var pendingIds: some Collection<Monitor.ID> {
        pending.keys
    }

    func schedule(
        revealing: Bool,
        for id: Monitor.ID,
        afterMilliseconds milliseconds: Double,
        fire: @escaping @MainActor () -> Void
    ) {
        guard pending[id]?.revealing != revealing else { return }
        cancel(id)
        let sleep = sleep
        let task = Task { [weak self] in
            do { try await sleep(.milliseconds(Int64(milliseconds.rounded()))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            pending[id] = nil
            fire()
        }
        pending[id] = (revealing, task)
    }

    func cancel(_ id: Monitor.ID) {
        pending.removeValue(forKey: id)?.task.cancel()
    }

    func cancelAll() {
        for entry in pending.values {
            entry.task.cancel()
        }
        pending = [:]
    }
}
