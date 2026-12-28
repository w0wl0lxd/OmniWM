// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePresentation {
    var warmsPreviews: Bool {
        guard let controller, controller.hasStartedServices, !controller.isLockScreenActive else { return false }
        return controller.motionPolicy.animationsEnabled
            && (controller.settings.gestures.workspaceSwipeEnabled
                || controller.settings.slideWorkspaceSwitchesUntracked)
    }

    func isBusy(_ monitorId: Monitor.ID) -> Bool {
        preparation != nil || flights[monitorId] != nil || pendingSwitches[monitorId] != nil
            || refreshController?.layoutState.modifierResizeDisplayId == monitorId.displayId
            || refreshController?.hasDisplayAnimationWork(for: monitorId.displayId) == true
    }

    func warmPreviewsAfterMotion() {
        guard warmsPreviews, let controller, let monitor = controller.monitorForInteraction() else { return }
        let isOverviewOpen = controller.isOverviewOpen()
        if !isOverviewOpen, !isBusy(monitor.id) {
            deferredWarms[monitor.id] = nil
            warmPreviews(on: monitor.id)
            return
        }
        deferredWarms[monitor.id] = deferredWarms[monitor.id] ?? 20
        if !isOverviewOpen { resumeDeferredWarms() }
    }

    func resumeDeferredWarms() {
        guard warmTask == nil, !deferredWarms.isEmpty else { return }
        warmTask = Task { [weak self, warmSleep] in
            repeat {
                do {
                    try await warmSleep(.milliseconds(100))
                    try Task.checkCancellation()
                } catch {
                    return
                }
            } while self?.warmSettledMonitors() == true
        }
    }

    private func warmSettledMonitors() -> Bool {
        let isOverviewOpen = controller?.isOverviewOpen() == true
        for (monitorId, polls) in deferredWarms where !isOverviewOpen {
            let keepsWaiting = polls > 1 && isBusy(monitorId)
            deferredWarms[monitorId] = keepsWaiting ? polls - 1 : nil
            if !keepsWaiting { warmPreviews(on: monitorId) }
        }
        if isOverviewOpen || deferredWarms.isEmpty { warmTask = nil }
        return warmTask != nil
    }

    func cancelDeferredWarms() {
        warmTask?.cancel()
        warmTask = nil
        deferredWarms.removeAll()
    }

    func warmPreviews() {
        guard let monitor = controller?.monitorForInteraction() else { return }
        warmPreviews(on: monitor.id)
    }

    private func warmPreviews(on monitorId: Monitor.ID) {
        guard warmsPreviews, preparation == nil, flights[monitorId] == nil, pendingSwitches[monitorId] == nil,
              let controller, !controller.isOverviewOpen(),
              let preparation = makePreparation(monitorId: monitorId, liveFrames: false)
        else { return }
        let surface = previewSurface(controller, for: monitorId)
        if controller.settings.slideWorkspaceSwitchesUntracked {
            captureIdleSource(of: preparation, on: surface)
        }
        queueDistantWarms(for: preparation)
        surface.warm(
            source: preparation.source.items,
            destination: (preparation.previous?.items ?? []) + (preparation.next?.items ?? []),
            monitor: preparation.monitor,
            workingFrame: preparation.frame,
            sourceWorkspace: preparation.source.id
        )
    }

    func captureIdleSource(of preparation: Preparation, on surface: WorkspaceSwipePreview) {
        let source = preparation.source
        guard !source.items.isEmpty || source.hasUnplacedWindows else { return }
        surface.captureIdleSourceIfStale(
            for: source.items, monitor: preparation.monitor, workingFrame: preparation.frame,
            sourceWorkspace: source.id, unplacedWindowIds: source.unplacedWindowIds
        )
    }

    func handleInvalidation(workspaceId: WorkspaceDescriptor.ID?, domains: InvalidationDomain) {
        if !domains.isDisjoint(with: .layoutCommit) {
            markWorkspacePreviewsDirty(workspaceId: workspaceId)
        }
        func invalidatesLayout(of flight: Flight) -> Bool {
            !domains.isDisjoint(with: .layoutCommit)
                && (workspaceId == nil || workspaceId == flight.preparation.source.id
                    || workspaceId == flight.destination.id)
        }
        if let pendingFlight, invalidatesLayout(of: pendingFlight) {
            self.pendingFlight = nil
        }
        for flight in Array(flights.values) {
            if flight.committing {
                if !participantsAreCurrent(flight) { cancel(flight, reason: "commit-superseded") }
            } else if flight.chained {
                if !participantsAreCurrent(flight) { cancel(flight, reason: "world-invalidated") }
            } else if invalidatesLayout(of: flight) {
                cancel(flight, reason: "world-invalidated")
            }
        }
    }

    func makePreparation(
        monitorId: Monitor.ID, chainedSource: Workspace? = nil, liveFrames: Bool = true
    ) -> Preparation? {
        guard let refreshController, let controller = refreshController.controller,
              let monitor = controller.workspaceManager.monitor(byId: monitorId),
              let current = chainedSource.flatMap({ controller.workspaceManager.descriptor(for: $0.id) })
              ?? controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId),
              let source = chainedSource
              ?? makeWorkspace(current.id, monitor: monitor, active: true, liveFrames: liveFrames)
        else { return nil }
        let navigation = controller.workspaceNavigationHandler
        let previous = navigation.swipeTargetWorkspace(
            isNext: false, from: current.id, on: monitorId, createIfNeeded: false
        )
        .flatMap { makeWorkspace($0.id, monitor: monitor, active: false) }
        let next = navigation.swipeTargetWorkspace(isNext: true, from: current.id, on: monitorId, createIfNeeded: false)
            .flatMap { makeWorkspace($0.id, monitor: monitor, active: false) }
        return Preparation(
            monitor: monitor,
            frame: controller.workspaceSwipeFrame(for: monitor, scale: refreshController.backingScale(for: monitor)),
            source: source,
            previous: previous,
            next: next
        )
    }

    func currentPreparation() -> Preparation? {
        guard let preparation, let refreshController, let controller = refreshController.controller,
              let monitor = controller.workspaceManager.monitor(byId: preparation.monitor.id),
              monitor.frame == preparation.monitor.frame,
              monitor.visibleFrame == preparation.monitor.visibleFrame,
              controller.workspaceSwipeFrame(for: monitor, scale: refreshController.backingScale(for: monitor))
              == preparation.frame
        else { return nil }
        let refreshedSource = preparation.sourceIsStale
            ? makeWorkspace(preparation.source.id, monitor: monitor, active: true) : nil
        return Preparation(
            monitor: monitor, frame: preparation.frame, source: refreshedSource ?? preparation.source,
            previous: preparation.previous, next: preparation.next
        )
    }

    func makeWorkspace(
        _ id: WorkspaceDescriptor.ID, monitor: Monitor, active: Bool, liveFrames: Bool = true
    ) -> Workspace? {
        guard let controller, let refreshController else { return nil }
        let entries = controller.workspaceManager.entries(in: id).filter {
            !controller.workspaceManager.isWindowSuppressedByMacOS($0.token)
        }
        guard entries.allSatisfy({ $0.layoutReason == .standard }) else { return nil }
        let frames: [WindowToken: CGRect]
        if controller.workspaceManager.activeLayoutKind(for: id) == .niri {
            frames = refreshController.niriHandler.settledFrames(in: id, visibleOnly: true) ?? [:]
        } else if let engine = controller.dwindleEngine,
                  let snapshot = refreshController.dwindleHandler.makeWorkspaceSnapshot(
                      workspaceId: id, monitor: monitor, resolveConstraints: false, isActiveWorkspace: active
                  )
        {
            let plan = refreshController.dwindleHandler.buildOnDemandLayoutPlan(snapshot: snapshot, engine: engine)
            frames = Dictionary(
                plan.diff.frameChanges.map { ($0.token, $0.frame) },
                uniquingKeysWith: { _, last in last }
            )
        } else {
            frames = [:]
        }
        let live = active && liveFrames
        let liveBounds = live ? batchedLiveBounds(for: entries, frames: frames, controller: controller) : [:]
        var focusRanks: [WindowToken: Int] = [:]
        controller.workspaceManager.indexWindowFocusRanks(into: &focusRanks)
        var items: [WorkspaceSwipePreview.Item] = []
        for entry in entries {
            guard let handle = controller.workspaceManager.handle(for: entry.token) else { return nil }
            let frame: CGRect?
            if entry.mode == .floating {
                frame = live ? liveFrame(for: entry, batchedBounds: liveBounds, controller: controller)
                    : controller.workspaceManager.resolvedFloatingFrame(for: entry.token, preferredMonitor: monitor)
            } else if let projected = frames[entry.token] {
                frame = live ? (liveFrame(for: entry, batchedBounds: liveBounds, controller: controller) ?? projected)
                    : projected
            } else {
                continue
            }
            guard let frame, !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0 else { return nil }
            if frame.intersects(monitor.visibleFrame) {
                items.append(.init(
                    handle: handle, frame: frame, floating: entry.mode == .floating, focusRank: focusRanks[entry.token]
                ))
            }
        }
        // An empty projection can precede the first layout. A partial one omits offscreen columns.
        let unplacedWindowIds = frames.isEmpty ? Set(entries.lazy.filter { $0.mode != .floating }.map(\.windowId)) : []
        return Workspace(id: id, items: items, unplacedWindowIds: unplacedWindowIds)
    }

    private func batchedLiveBounds(
        for entries: [WindowState],
        frames: [WindowToken: CGRect],
        controller: WMController
    ) -> [UInt32: CGRect] {
        var windowIds: [UInt32] = []
        windowIds.reserveCapacity(entries.count)
        for entry in entries where entry.axRef != nil && (entry.mode == .floating || frames[entry.token] != nil) {
            if let windowId = UInt32(exactly: entry.windowId) {
                windowIds.append(windowId)
            }
        }
        guard !windowIds.isEmpty else { return [:] }
        return controller.layoutRefreshController.windowBoundsProvider(windowIds)
    }

    private func liveFrame(
        for entry: WindowState,
        batchedBounds: [UInt32: CGRect],
        controller: WMController
    ) -> CGRect? {
        guard entry.axRef != nil else { return controller.shellAppWindowManager.frame(for: entry.token) }
        if let windowId = UInt32(exactly: entry.windowId), let bounds = batchedBounds[windowId] {
            return ScreenCoordinateSpace.toAppKit(rect: bounds)
        }
        return controller.axManager.lastAppliedFrame(for: entry.windowId)
    }

    func participantsAreCurrent(_ flight: Flight) -> Bool {
        guard let controller,
              let monitor = controller.workspaceManager.monitor(byId: flight.preparation.monitor.id),
              monitor.frame == flight.preparation.monitor.frame,
              monitor.visibleFrame == flight.preparation.monitor.visibleFrame,
              !controller.isOverviewOpen(),
              let activeId = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id,
              activeId == (flight.committing ? flight.destination.id : flight.preparation.source.id)
              || (flight.phase == .committing && activeId == flight.preparation.source.id)
        else { return false }
        let manager = controller.workspaceManager
        let context = manager.monitorResolutionContext()
        func isCurrent(_ workspace: Workspace) -> Bool {
            guard manager.resolvedWorkspaceMonitorId(for: workspace.id, context: context) == monitor.id else {
                return false
            }
            for item in workspace.items {
                guard item.handle.token == item.token,
                      manager.withEntry(item.token, { entry in
                          entry.workspaceId == workspace.id && entry.layoutReason == .standard
                              && !manager.isWindowSuppressedByMacOS(entry)
                      }) == true
                else { return false }
            }
            return true
        }
        return isCurrent(flight.preparation.source) && isCurrent(flight.destination)
    }
}

extension WMController {
    func workspaceSwipeFrame(for monitor: borrowing Monitor, scale: CGFloat) -> CGRect {
        let revision = settings.layoutConfigurationRevision
        let keepAliveClearance = keepAliveLayoutClearance(for: monitor)
        let cachedFrame = Self.cachedSwipeLayoutFrame(
            &cachedMonitorLayout,
            monitor: monitor,
            scale: scale,
            revision: revision,
            keepAliveClearance: keepAliveClearance
        )
        let layoutFrame = cachedFrame ?? layoutFrames(for: monitor, scale: scale).fullscreenLayoutFrame
        let visibleFrame = monitor.visibleFrame
        let slideFrame = visibleFrame.intersection(layoutFrame)
        return slideFrame.isEmpty ? visibleFrame : slideFrame
    }

    private static func cachedSwipeLayoutFrame(
        _ layout: inout MonitorLayoutCacheEntry?,
        monitor: borrowing Monitor,
        scale: CGFloat,
        revision: UInt64,
        keepAliveClearance: ParkingEdgeKeepAliveReservation
    ) -> CGRect? {
        switch layout {
        case let .some(layout):
            guard layout.key.scale == scale,
                  layout.key.revision == revision,
                  layout.key.keepAliveClearance == keepAliveClearance,
                  layout.key.monitor == monitor
            else { return nil }
            return layout.value.fullscreenLayoutFrame
        case .none:
            return nil
        }
    }
}
