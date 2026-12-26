// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePresentation {
    func isCurrent(_ flight: Flight) -> Bool {
        flights[flight.preparation.monitor.id] === flight
    }

    func handOff(
        from predecessor: Flight, into preparation: Preparation, toward destination: Workspace,
        using preview: WorkspaceSwipePreview, swallowsGesture: Bool
    ) -> Bool? {
        sample(predecessor, at: mediaTimeProvider())
        guard predecessor.preparation.frame == preparation.frame,
              preview.replace(
                  source: preparation.source.items,
                  destination: destination.items,
                  monitor: preparation.monitor,
                  workingFrame: preparation.frame,
                  destinationWorkspace: destination.id,
                  allowsPlaceholders: true, refreshesWindows: swallowsGesture,
                  previousOffsets: (predecessor.offset(destination: false), predecessor.offset(destination: true))
              )
        else {
            let handled = fallBackWithoutAnimation(from: predecessor, swallowsGesture: swallowsGesture)
            if !swallowsGesture {
                preview.warm(
                    source: preparation.source.items, destination: destination.items,
                    monitor: preparation.monitor, workingFrame: preparation.frame,
                    sourceWorkspace: preparation.source.id
                )
            }
            return handled
        }
        if !predecessor.committing { commit(predecessor) }
        guard isCurrent(predecessor), predecessor.committing else { return false }
        cancel(predecessor, reason: "chained", keepingPreview: true, keepingDisplayLink: true)
        return nil
    }

    func prefetchChainTargets(after flight: Flight) {
        let preparation = flight.preparation
        guard flight.motion.target == 1,
              let preview = previews[preparation.monitor.id],
              let next = makePreparation(monitorId: preparation.monitor.id, chainedSource: flight.destination)
        else { return }
        let forward = flight.visualSign > 0 ? next.next : next.previous
        let reverse = flight.visualSign > 0 ? next.previous : next.next
        preview.prefetch(
            shown: preparation.source.items + flight.destination.items,
            upcoming: (forward?.items ?? []) + (reverse?.items ?? []),
            monitor: next.monitor,
            workingFrame: next.frame
        )
    }

    func refuseOrFallBack(from predecessor: Flight, axis: WorkspaceSwipeAxis, cumulative: Double) -> Bool {
        guard let controller,
              let isNext = TrackpadGestureIntent.isNextWorkspace(
                  axis: axis, displacement: cumulative, naturalDirection: controller.settings.gestures.invertDirection
              ),
              let target = controller.workspaceNavigationHandler.swipeTargetWorkspace(
                  isNext: isNext,
                  from: predecessor.destination.id,
                  on: predecessor.preparation.monitor.id,
                  createIfNeeded: false
              ),
              target.id != predecessor.destination.id
        else {
            trace("chain-refused")
            return true
        }
        return fallBackWithoutAnimation(from: predecessor, swallowsGesture: true)
    }

    func stopDetachedPreview(_ preview: WorkspaceSwipePreview, displayId: CGDirectDisplayID) {
        preview.stop()
        refreshController?.stopDisplayLinkIfIdle(for: displayId)
    }

    func fallBackWithoutAnimation(from predecessor: Flight, swallowsGesture: Bool) -> Bool {
        if !predecessor.committing { commit(predecessor) }
        guard isCurrent(predecessor), predecessor.committing else { return false }
        if swallowsGesture {
            trace("chain-fallback", progress: predecessor.progress, flightSerial: predecessor.serial)
            return true
        }
        cancel(predecessor, reason: "chain-fallback")
        return false
    }

    func createdDestination(isNext: Bool, from preparation: Preparation) -> Workspace? {
        guard let controller, isNext,
              let created = controller.workspaceNavigationHandler.swipeTargetWorkspace(
                  isNext: true, from: preparation.source.id, on: preparation.monitor.id, createIfNeeded: true
              )
        else { return nil }
        return makeWorkspace(created.id, monitor: preparation.monitor, active: false)
    }
}
