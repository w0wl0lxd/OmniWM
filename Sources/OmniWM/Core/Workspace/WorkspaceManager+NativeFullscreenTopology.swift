// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WorkspaceManager {
    func commitSpaceTopology(_ topology: SpaceTopology) {
        let topology = topology.normalizingDisplayIdentifiers(using: monitors)
        guard topology != spaceTopology else { return }
        let hasFullscreenSpaces = !spaceTopology.fullscreenSpaceIds.isEmpty || !topology.fullscreenSpaceIds.isEmpty
        let surfaceScope: SessionSurfaceInvalidationScope? = if !hasFullscreenSpaces {
            nil
        } else if !spaceTopology.hasSameDisplayFullscreenState(as: topology) {
            .full
        } else if let token = borderFocusToken,
                  spaceTopology.isDesktopWindowCoveredByFullscreen(token.windowId)
                  != topology.isDesktopWindowCoveredByFullscreen(token.windowId)
        {
            .border
        } else {
            nil
        }
        recordReconcileEvent(.spaceTopologyChanged(topology: topology, source: .service))
        if let surfaceScope {
            onRuntimeInvalidation?(nil, [], surfaceScope)
        }
    }

    func reconcileNativeFullscreenWithTopology(previousTopologies: [SpaceTopology] = []) {
        let topology = spaceTopology
        guard topology.isPopulated else { return }
        for entry in allEntries() where shouldReconcileNativeFullscreenWithTopology(entry) {
            reconcileNativeFullscreenWithTopology(for: entry.token, previousTopologies: previousTopologies)
        }
    }

    @discardableResult
    func reconcileNativeFullscreenWithTopology(
        for token: WindowToken,
        previousTopologies: [SpaceTopology] = []
    ) -> Bool {
        let topology = spaceTopology
        guard topology.isPopulated,
              let entry = entry(for: token),
              shouldReconcileNativeFullscreenWithTopology(entry),
              entry.windowId > 0
        else {
            return false
        }

        let isSuspended = entry.layoutReason == .nativeFullscreen
        guard let spaceId = topology.spaceForWindow(entry.windowId) else {
            guard isSuspended,
                  hasLostFullscreenSpace(windowId: entry.windowId, previousTopologies: previousTopologies)
            else { return false }
            return restoreNativeFullscreenRecord(for: entry.token, clearsNativeFocusOwner: false)
        }

        let onFullscreenSpace = topology.isFullscreenSpace(spaceId)
        if onFullscreenSpace, !isSuspended, topology.isCurrentSpace(spaceId) {
            return markNativeFullscreenSuspended(entry.token, ownsNativeFocus: false)
        }
        if !onFullscreenSpace, isSuspended {
            return restoreNativeFullscreenRecord(
                for: entry.token,
                clearsNativeFocusOwner: false
            )
        }
        return false
    }

    private func shouldReconcileNativeFullscreenWithTopology(_ entry: WindowState) -> Bool {
        entry.mode == .tiling
            || entry.layoutReason == .nativeFullscreen
            || nativeFullscreenRecord(for: entry.token) != nil
    }

    // macOS destroys a native fullscreen Space on exit, and the window can stay unmapped until its
    // desktop Space reports it, so the previous topologies are the only evidence of the exit.
    private func hasLostFullscreenSpace(windowId: Int, previousTopologies: [SpaceTopology]) -> Bool {
        previousTopologies.contains { previous in
            guard let previousSpaceId = previous.spaceForWindow(windowId) else { return false }
            return previous.isFullscreenSpace(previousSpaceId) && !spaceTopology.isFullscreenSpace(previousSpaceId)
        }
    }

    func isWindowOnObservedNativeFullscreenSpace(_ windowId: Int) -> Bool {
        spaceTopology.isWindowOnFullscreenSpace(windowId)
    }
}
