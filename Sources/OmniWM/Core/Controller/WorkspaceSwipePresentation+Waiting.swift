// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePresentation {
    private static let pictureWaitPolls = 2

    @MainActor
    final class PendingSwitch {
        let flight: Flight
        let isNext: Bool?
        let deadline: TimeInterval
        let plainSwitch: () -> Void
        var pollsLeft: Int
        var task: Task<Void, Never>?

        init(flight: Flight, isNext: Bool?, deadline: TimeInterval, pollsLeft: Int, plainSwitch: @escaping () -> Void) {
            self.flight = flight
            self.isNext = isNext
            self.deadline = deadline
            self.pollsLeft = pollsLeft
            self.plainSwitch = plainSwitch
        }
    }

    func warmPreviewsOnIntent() {
        guard let monitor = controller?.monitorForInteraction(), !isBusy(monitor.id) else { return }
        warmPreviews()
    }

    func claimFreshSource(of preparation: Preparation, on preview: WorkspaceSwipePreview) -> Bool {
        preview.claimFreshSource(
            for: preparation.source.items, monitor: preparation.monitor, workingFrame: preparation.frame,
            sourceWorkspace: preparation.source.id, needsSnapshot: preparation.source.hasUnplacedWindows
        )
    }

    func holdSwitch(
        _ flight: Flight, isNext: Bool?, on preview: WorkspaceSwipePreview, replacing replaced: PendingSwitch?,
        orElse plainSwitch: @escaping () -> Void
    ) -> Bool {
        let now = mediaTimeProvider()
        let frame = frameDuration(on: flight.preparation.monitor)
        let deadline = replaced?.deadline ?? now + frame * Double(Self.pictureWaitPolls)
        let pollsLeft = replaced?.pollsLeft ?? Self.pictureWaitPolls
        guard pollsLeft > 0, now < deadline,
              !canShowImmediately(flight, on: preview)
        else { return false }
        let preparation = flight.preparation
        captureIdleSource(of: preparation, on: preview)
        preview.warm(
            source: preparation.source.items, destination: flight.destination.items,
            monitor: preparation.monitor, workingFrame: preparation.frame, sourceWorkspace: preparation.source.id
        )
        guard expectsPictures(on: preview) else { return false }
        let pending = PendingSwitch(
            flight: flight, isNext: isNext, deadline: deadline, pollsLeft: pollsLeft, plainSwitch: plainSwitch
        )
        pendingSwitches[preparation.monitor.id] = pending
        trace("keyboard-wait")
        pending.task = Task { [weak self, weak pending, pendingSleep] in
            repeat {
                do {
                    try await pendingSleep(.seconds(frame))
                    try Task.checkCancellation()
                } catch {
                    return
                }
            } while self?.keepsWaiting(pending) == true
        }
        return true
    }

    @discardableResult
    func dropPendingSwitch(on monitorId: Monitor.ID) -> PendingSwitch? {
        guard let pending = pendingSwitches[monitorId] else { return nil }
        pendingSwitches[monitorId] = nil
        pending.task?.cancel()
        return pending
    }

    func settlePendingSwitches() {
        guard !pendingSwitches.isEmpty else { return }
        for pending in Array(pendingSwitches.values) {
            settle(pending)
        }
    }

    private func keepsWaiting(_ pending: PendingSwitch?) -> Bool {
        guard let pending else { return false }
        let monitorId = pending.flight.preparation.monitor.id
        guard pendingSwitches[monitorId] === pending, let preview = previews[monitorId] else { return false }
        pending.pollsLeft -= 1
        if !canShowImmediately(pending.flight, on: preview), expectsPictures(on: preview),
           pending.pollsLeft > 0, mediaTimeProvider() < pending.deadline
        {
            return true
        }
        settle(pending)
        return false
    }

    private func settle(_ pending: PendingSwitch) {
        let flight = pending.flight
        let monitorId = flight.preparation.monitor.id
        guard pendingSwitches[monitorId] === pending else { return }
        dropPendingSwitch(on: monitorId)
        guard let manager = controller?.workspaceManager,
              manager.activeWorkspaceOrFirst(on: monitorId)?.id == flight.preparation.source.id,
              manager.descriptor(for: flight.destination.id) != nil
        else {
            trace("keyboard-wait-superseded")
            return
        }
        if animateSwitch(
            to: flight.destination.id, on: monitorId, isNext: pending.isNext, focusOrigin: flight.focusOrigin,
            requestedAt: flight.timing?.requestedAt
        ) {
            trace("keyboard-wait-ready")
            return
        }
        trace("keyboard-wait-expired")
        FallbackFiringRecorder.shared.note(.capture, "workspaceSlideWaitExpired")
        pending.plainSwitch()
    }

    private func canShowImmediately(_ flight: Flight, on preview: WorkspaceSwipePreview) -> Bool {
        let preparation = flight.preparation
        let items = preparation.source.items + flight.destination.items
        if items.isEmpty, !preparation.source.hasUnplacedWindows { return true }
        if !preparation.source.items.isEmpty || preparation.source.hasUnplacedWindows,
           claimFreshSource(of: preparation, on: preview) { return true }
        let scale = preview.sessionScale?.windows ?? preparation.monitor.backingScale
        return items.contains { preview.pictureAge(of: $0, scale: scale) != .outdated }
    }

    private func expectsPictures(on preview: WorkspaceSwipePreview) -> Bool {
        preview.isWarming || preview.sourceSnapshotTask != nil
    }
}
