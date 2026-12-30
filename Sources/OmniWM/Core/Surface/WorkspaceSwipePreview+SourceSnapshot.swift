// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

extension WorkspaceSwipePreview {
    func prepare(source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil) {
        let scene = scaled(Scene(
            source: source, destination: destination, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: nil
        ), raising: false)
        if panel == nil, snapshotKey != scene.key { dropSourceSnapshot() }
        prepareBackdrop(for: monitor)
        reconcile(scene, includeSource: needsSourceWindows, warming: false)
    }

    var needsSourceWindows: Bool {
        sourceSnapshotTask == nil && sourceSnapshot == nil
    }

    func startPresentationCaptures() {
        guard let scene else { return }
        reconcile(scene, includeSource: needsSourceWindows, warming: false)
    }

    func warm(
        source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil,
        sourceWorkspace: WorkspaceDescriptor.ID? = nil
    ) {
        guard panel == nil else { return }
        let scene = scaled(Scene(
            source: source, destination: destination, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: sourceWorkspace
        ), raising: true)
        prepareBackdrop(for: monitor)
        dropExpiredIdleSource()
        let snapshotCoversSource = !snapshotState.isIdle && snapshotKey == scene.key
            && (sourceSnapshot != nil || sourceSnapshotTask != nil && !snapshotState.isSlow)
        sourceFallback = snapshotCoversSource ? scene : nil
        warmedSource = scene.source
        warmedItems = scene.destination + scene.source
        reconcile(scene, includeSource: !snapshotCoversSource, warming: true)
    }

    func captureSource(
        monitor: Monitor, workingFrame: CGRect? = nil, sourceWorkspace: WorkspaceDescriptor.ID? = nil,
        items: [Item] = [], unplacedWindowIds: Set<Int> = []
    ) {
        guard panel == nil else { return }
        dropSourceSnapshot()
        guard hasCaptureAccess() else { return }
        let key = WorkspaceSwipeDisplaySnapshot.Key(monitor: monitor, frame: workingFrame, workspace: sourceWorkspace)
        guard key.hasValidFrame else { return }
        if capture.isPresenting { capture.clear() }
        freshAfter = capture.coordinator.nextUse()
        snapshotKey = key
        snapshotState.monitor = monitor
        snapshotState.unplacedWindowIds = unplacedWindowIds
        snapshotWindowIds = snapshotState.windowIds(for: items)
        contactDeadline = dispatchNow() + WorkspaceSwipeDisplaySnapshot.refreshInterval
        takeSourceSnapshot(monitor: monitor)
    }

    func startRefreshing(monitor: Monitor) {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let interval = WorkspaceSwipeDisplaySnapshot.refreshInterval
        timer.schedule(deadline: contactDeadline ?? dispatchNow() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.refreshSource(monitor: monitor) }
        refreshTimer = timer
        timer.activate()
    }

    func refreshSource(monitor: Monitor) {
        guard refreshTimer != nil, sourceSnapshotTask == nil else { return }
        takeSourceSnapshot(monitor: monitor)
    }

    func takeSourceSnapshot(monitor: Monitor) {
        guard let key = snapshotKey else { return }
        guard hasCaptureAccess() else {
            sourceSnapshotUnavailable(for: key)
            return
        }
        guard let reservation = capture.reserveSnapshot(bytes: key.estimatedBytes) else {
            FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeSnapshotBudget")
            sourceSnapshotUnavailable(for: key)
            return
        }
        sourceSnapshotTask = Task { [weak self, captureDisplay, windowIds = snapshotWindowIds] in
            guard !Task.isCancelled else { return }
            let image = await captureDisplay(monitor, key.frame, windowIds)
            guard let self, !Task.isCancelled, snapshotKey == key else { return }
            slowSnapshotTask?.cancel()
            slowSnapshotTask = nil
            let wasInvalidated = hasStaleContactCapture
            sourceSnapshotTask = nil
            guard hasCaptureAccess(), let image, key.covers(image),
                  reservation.resize(to: image.bytesPerRow * image.height)
            else {
                _ = reservation.resize(to: 0)
                sourceSnapshotUnavailable(for: key)
                return
            }
            if wasInvalidated {
                _ = reservation.resize(to: 0)
                recaptureSource()
                return
            }
            sourceFallback = nil
            snapshotState.capturedAt = now()
            let snapshot = SourceSnapshot(key: key, image: image, reservation: reservation)
            compareSourcePictures(with: snapshot)
            adoptSourceSnapshot(snapshot)
        }
        if panel == nil { warmSourceIfSlow(key) }
    }

    private func warmSourceIfSlow(_ key: WorkspaceSwipeDisplaySnapshot.Key) {
        slowSnapshotTask = Task { [weak self, snapshotSleep] in
            do {
                try await snapshotSleep(Self.slowSnapshotDelay)
                try Task.checkCancellation()
            } catch {
                return
            }
            guard let self, snapshotKey == key, sourceSnapshotTask != nil else { return }
            snapshotState.isSlow = true
            warmSourceFallback()
        }
    }

    func needsRecapture(for scene: Scene) -> Bool {
        hasStaleContactCapture
            || (hasExpiredSnapshot && readyFrames(for: scene.source, scale: scene.windowScale) != nil)
    }

    func recaptureSource() {
        guard panel == nil, let key = snapshotKey, let monitor = snapshotState.monitor else { return }
        let fallback = sourceFallback
        captureSource(
            monitor: monitor, workingFrame: key.frame, sourceWorkspace: key.workspace,
            items: warmedSource, unplacedWindowIds: snapshotState.unplacedWindowIds
        )
        sourceFallback = fallback
    }

    private func sourceSnapshotUnavailable(for key: WorkspaceSwipeDisplaySnapshot.Key) {
        guard snapshotKey == key else { return }
        contactDeadline = nil
        if !hasCaptureAccess() {
            freezeSource()
            if panel == nil { sourceSnapshot = nil }
            panel?.orderOut(nil)
            return
        }
        if sourceSnapshot != nil, panel != nil { return }
        sourceSnapshot = nil
        refreshTimer?.cancel()
        refreshTimer = nil
        warmSourceFallback()
    }

    private func warmSourceFallback() {
        let fallback = sourceFallback
        sourceFallback = nil
        if let scene {
            if scene.source.isEmpty { panel?.showWithSourceSnapshot() }
            reconcile(scene, includeSource: true, warming: false)
        } else if let fallback {
            reconcile(fallback, includeSource: true, warming: true)
        }
    }

    func freezeSource() {
        refreshTimer?.cancel()
        refreshTimer = nil
        sourceSnapshotTask?.cancel()
        sourceSnapshotTask = nil
        slowSnapshotTask?.cancel()
        slowSnapshotTask = nil
        sourceFallback = nil
        panel?.cancelPendingReveal()
    }

    func dropSourceSnapshot(chaining: Bool = false) {
        freezeSource()
        snapshotState = SnapshotState()
        contactDeadline = nil
        if !chaining { freshAfter = nil }
        snapshotKey = nil
        snapshotWindowIds.removeAll()
        sourceSnapshot = nil
        sourceSnapshotLayer = nil
    }

    func prefetch(shown: [Item], upcoming: [Item], monitor: Monitor, workingFrame: CGRect? = nil) {
        guard panel != nil else { return }
        let combined = !needsSourceWindows
        let scene = scaled(Scene(
            source: shown.filter { item in
                contents[item.handle]?.contains { !combined || !$0.isSource } == true
            }, destination: upcoming,
            monitor: monitor, workingFrame: workingFrame, sourceWorkspace: nil
        ), raising: false)
        let shownScale = self.scene?.windowScale ?? scene.windowScale
        let live = scene.requests(for: scene.source, scale: max(shownScale, scene.windowScale))
        let next = scene.requests(for: scene.destination)
        capture.discardInsufficientPreviews(for: next + live)
        let liveHandles = Set(live.map(\.handle))
        let missing = next.filter { request in
            if combined, self.scene?.source.contains(where: { $0.handle === request.handle }) == true { return false }
            return needsRefresh(request) || !isCurrent(request.handle)
        }
        let refreshing = Set(missing.map(\.handle)).subtracting(liveHandles)
        noteRequestedSizes(for: scene.source + scene.destination)
        isReconciling = true
        defer { isReconciling = false }
        capture.reconcile(
            represented: liveHandles.union(next.map(\.handle)),
            visible: live + missing,
            retainingUnrepresentedPreviews: true,
            firstFrameHandles: refreshing,
            refreshing: refreshing,
            requiresFreshFrames: freshAfter != nil
        )
    }

    func scaled(_ scene: consuming Scene, raising: Bool) -> Scene {
        let fitting = scene.sharpBytes <= WorkspaceSwipeDisplaySnapshot.sharpSetBudget ? scene.key.scale : 1
        if !raising, let sessionScale, sessionScale.display == scene.key.scale {
            scene.windowScale = min(sessionScale.windows, fitting)
        } else {
            scene.windowScale = fitting
        }
        sessionScale = (scene.key.scale, scene.windowScale)
        return scene
    }

    func prepareBackdrop(for monitor: Monitor) {
        if !backdrop.hasImage(for: monitor), hasCaptureAccess() { _ = backdrop.glass(for: monitor) }
    }

    func reconcile(_ scene: Scene, includeSource: Bool, warming: Bool) {
        let destination = scene.requests(for: scene.destination)
        let requests = includeSource ? destination + scene.requests(for: scene.source) : destination
        capture.discardInsufficientPreviews(for: requests)
        noteRequestedSizes(for: scene.destination + (includeSource ? scene.source : []))
        let requested = warming
            ? requests
            .filter { staleWindows.contains($0.handle) || needsRefresh($0) || hasResized($0.handle) } : requests
        isWarming = warming
        isReconciling = true
        defer { isReconciling = false }
        capture.reconcile(
            represented: Set(requests.map(\.handle)),
            visible: requested,
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: warming,
            refreshing: warming ? Set(requested.map(\.handle)) : [],
            requiresFreshFrames: !staleWindows.isEmpty || (!warming && freshAfter != nil)
        )
    }

    func captureDistant(_ requests: [OverviewPreviewRequest]) {
        let handles = Set(requests.map(\.handle))
        isWarming = true
        isReconciling = true
        defer { isReconciling = false }
        capture.reconcile(
            represented: handles,
            visible: requests,
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: true,
            refreshing: handles
        )
    }

    func adoptSourceSnapshot(_ snapshot: SourceSnapshot) {
        let previous = sourceSnapshot
        sourceSnapshot = snapshot
        guard let sourceLayer = panel?.sourceLayer else {
            onFrameAvailable?()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let sourceSnapshotLayer {
            CATransaction.setCompletionBlock { withExtendedLifetime(previous) {} }
            sourceSnapshotLayer.contents = snapshot.image
        } else {
            if let scene {
                for item in scene.source {
                    contents[item.handle]?.removeAll(where: \.isSource)
                    if contents[item.handle]?.isEmpty == true { contents[item.handle] = nil }
                }
            }
            let items = scene?.source ?? []
            sourceLayer.sublayers = makeSourceSnapshotLayers(snapshot, items: items)
            sourceSnapshotLayer = sourceLayer.sublayers?.last
            sourceMask?.sublayers = WorkspaceSwipeGlass.makeSilhouette(
                of: items.map(\.frame), in: snapshot.key.frame
            ).sublayers
            traceDisplayPicture(snapshot, of: items)
        }
        CATransaction.commit()
        if previous == nil { panel?.showWithSourceSnapshot() }
    }

    func captureReadinessChanged() {
        if isWarming, !capture.hasPendingFirstFrames {
            isWarming = false
            capture.clear()
            onWarmupFinished()
        } else if let panel, panel.replacement != nil, !hasCaptureAccess() {
            panel.orderOut(nil)
        } else if !capture.hasPendingFirstFrames, hasCaptureAccess() {
            panel?.stopWaitingForDestination()
        }
    }

    func isCurrent(_ handle: WindowHandle) -> Bool {
        guard let freshAfter else { return true }
        return (capture.previewCache[handle]?.capturedAt ?? 0) > freshAfter
    }

    func readyFrames(
        for items: [Item], scale: CGFloat, allowsPlaceholders: Bool = false
    ) -> [WindowHandle: OverviewPreviewFrame]? {
        guard !items.isEmpty else { return [:] }
        let requests = items.map { $0.captureRequest(backingScale: scale) }
        capture.discardInsufficientPreviews(for: requests)
        var result: [WindowHandle: OverviewPreviewFrame] = [:]
        result.reserveCapacity(items.count)
        for (item, request) in zip(items, requests) {
            guard item.token == request.token else { return nil }
            if washedOutApps.contains(item.token.pid) {
                FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeWashedOutPicture")
                continue
            }
            if freshAfter == nil, staleWindows.contains(item.handle) {
                if allowsPlaceholders { continue }
                return nil
            }
            if allowsPlaceholders, pictureAge(of: item, scale: scale) == .outdated { continue }
            guard let frame = capture.preview(satisfying: request) else {
                if allowsPlaceholders { continue }
                return nil
            }
            if allowsPlaceholders || isCurrent(item.handle) { result[item.handle] = frame }
        }
        return result
    }

    func updatePreview(_ frame: OverviewPreviewFrame, for handle: WindowHandle, fades: Bool) {
        guard !washedOutApps.contains(handle.token.pid), let presentation, let layers = contents[handle] else { return }
        for content in layers where content.request.token == handle.token && frame.covers(content.request) {
            guard content.preview !== frame,
                  !content.isSource || (needsSourceWindows && (!isVisible || content.preview == nil))
            else { continue }
            let first = content.preview == nil
            presentation.retainAdmitted(frame)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.update(frame, presentation: presentation, fades: fades)
            CATransaction.commit()
            if !content.isSource, hasCaptureAccess(),
               panel?.waitingForRefresh.remove(ObjectIdentifier(handle)) != nil
            {
                panel?.showIfReady()
            }
            if first, hasCaptureAccess() {
                panel?.receivedFrame(source: content.isSource)
                if !content.isSource, panel?.replacement != nil {
                    completeReturnFrame()
                } else if panel?.replacement == nil, freshness[handle]?.needsBlur == false {
                    refreshLiveSilhouettes()
                }
            }
        }
    }
}
