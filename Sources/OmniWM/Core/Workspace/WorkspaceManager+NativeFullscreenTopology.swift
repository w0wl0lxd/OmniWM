// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WorkspaceManager {
    func commitSpaceTopology(_ topology: SpaceTopology) {
        let topology = topology.normalizingDisplayIdentifiers(using: monitors)
        guard topology != spaceTopology else { return }
        recordReconcileEvent(.spaceTopologyChanged(topology: topology, source: .service))
    }

    func reconcileNativeFullscreenWithTopology(
        previousTopology: SpaceTopology? = nil
    ) {
        reconcileNativeFullscreenWithTopology(
            previousTopologies: previousTopology.map { [$0] } ?? []
        )
    }

    func reconcileNativeFullscreenWithTopology(
        previousTopologies: [SpaceTopology]
    ) {
        let topology = spaceTopology
        guard topology.isPopulated else { return }
        for entry in allEntries() where entry.mode == .tiling {
            reconcileNativeFullscreenWithTopology(
                for: entry.token,
                previousTopologies: previousTopologies
            )
        }
    }

    @discardableResult
    func reconcileNativeFullscreenWithTopology(
        for token: WindowToken,
        previousTopology: SpaceTopology? = nil
    ) -> Bool {
        reconcileNativeFullscreenWithTopology(
            for: token,
            previousTopologies: previousTopology.map { [$0] } ?? []
        )
    }

    @discardableResult
    func reconcileNativeFullscreenWithTopology(
        for token: WindowToken,
        previousTopologies: [SpaceTopology]
    ) -> Bool {
        let topology = spaceTopology
        guard topology.isPopulated,
              let entry = entry(for: token),
              entry.mode == .tiling,
              entry.windowId > 0
        else {
            return false
        }

        let isSuspended = entry.layoutReason == .nativeFullscreen
        guard let spaceId = topology.spaceForWindow(entry.windowId) else {
            if isSuspended,
               previousTopologies.contains(where: { previousTopology in
                   guard let previousSpaceId = previousTopology.spaceForWindow(entry.windowId),
                         previousTopology.isFullscreenSpace(previousSpaceId)
                   else { return false }
                   return !topology.fullscreenSpaceIds.contains(previousSpaceId)
               })
            {
                return restoreNativeFullscreenRecord(
                    for: entry.token,
                    clearsNativeFocusOwner: false
                )
            }
            return false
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

    func isWindowOnObservedNativeFullscreenSpace(_ windowId: Int) -> Bool {
        spaceTopology.isWindowOnFullscreenSpace(windowId)
    }
}
