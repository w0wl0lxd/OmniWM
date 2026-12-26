// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension WorkspaceSwipePreview {
    enum DistantWarmup {
        case started, upToDate, refused
    }

    func warmDistant(
        _ items: [Item], recapturingBefore cutoff: TimeInterval?, monitor: Monitor, workingFrame: CGRect? = nil
    ) -> DistantWarmup {
        var scene = Scene(
            source: warmedSource, destination: items, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: nil
        )
        guard panel == nil, !isWarming, hasCaptureAccess(), !capture.coordinator.isUnderMemoryPressure,
              let sessionScale, sessionScale.display == scene.key.scale
        else { return .refused }
        let fitting = scene.sharpBytes <= WorkspaceSwipeDisplaySnapshot.sharpSetBudget ? scene.key.scale : 1
        scene.windowScale = min(sessionScale.windows, fitting)
        let kept = warmedItems
        guard fitsBudget(kept, scale: sessionScale.windows, adding: scene.destination, scale: scene.windowScale)
        else { return .refused }

        noteRequestedSizes(for: scene.destination)
        let missing = scene.requests(for: scene.destination).filter { request in
            capture.preview(satisfying: request) == nil || hasResized(request.handle)
                || isOutdated(request.handle, cutoff: cutoff)
        }
        warmedItems += scene.destination
        if !missing.isEmpty { captureDistant(missing) }
        for item in kept {
            _ = capture.preview(for: item.handle)
        }
        return missing.isEmpty ? .upToDate : .started
    }

    private func isOutdated(_ handle: WindowHandle, cutoff: TimeInterval?) -> Bool {
        guard let state = freshness[handle], !state.isDirty else { return true }
        return cutoff.map { state.capturedAt < $0 } ?? false
    }

    private func fitsBudget(
        _ kept: [Item], scale keptScale: CGFloat, adding added: [Item], scale addedScale: CGFloat
    ) -> Bool {
        let usage = capture.budgetUsage
        var bytes = max(0, usage.retainedBytes - capture.cachedByteCount) + usage.reservedBytes
        for (items, scale) in [(kept, keptScale), (added, addedScale)] {
            for item in items {
                let cost = WorkspaceSwipeDisplaySnapshot.estimatedBytes(of: item.frame, scale: scale)
                let (sum, overflow) = bytes.addingReportingOverflow(cost)
                guard !overflow else { return false }
                bytes = sum
            }
        }
        return bytes <= capture.maximumRetainedBytes
    }
}
