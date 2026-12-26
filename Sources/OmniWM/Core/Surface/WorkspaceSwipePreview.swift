// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class WorkspaceSwipePreview {
    private let ownedWindowRegistry: OwnedWindowRegistry
    let capture: OverviewThumbnailCapture
    let hasCaptureAccess: @MainActor () -> Bool
    let backdrop: WorkspaceSwipeBackdrop
    private let captureDisplay: @MainActor (Monitor, CGRect, Set<Int>) async -> CGImage?
    private let snapshotSleep: @MainActor (Duration) async throws -> Void
    let now: () -> TimeInterval
    let freshnessTTL: TimeInterval
    var freshness: [WindowHandle: Freshness] = [:]
    var requestedSizes: [WindowHandle: CGSize] = [:]
    private(set) var isReconciling = false
    var snapshotState = SnapshotState()
    private(set) var sourceSnapshot: SourceSnapshot?
    private(set) var snapshotKey: WorkspaceSwipeDisplaySnapshot.Key?
    private var sourceFallback: Scene?
    private var snapshotWindowIds: Set<Int> = []
    private var contactDeadline: DispatchTime?
    private var refreshTimer: DispatchSourceTimer?
    private var freshAfter: UInt64?
    private var staleWindows: Set<WindowHandle> = []
    private let dispatchNow: @MainActor () -> DispatchTime
    private var sourceSnapshotLayer: CALayer?
    private(set) var sourceSnapshotTask: Task<Void, Never>?
    private var slowSnapshotTask: Task<Void, Never>?
    private(set) var destinationWaitTask: Task<Void, Never>?
    private var scene: Scene?
    private(set) var sessionScale: (display: CGFloat, windows: CGFloat)?
    private var presentation: PreviewCaptureCoordinator.Presentation?
    private(set) var panel: WorkspaceSwipePreviewPanel?
    var sourceLayer: CALayer? {
        panel?.sourceLayer
    }

    var destinationLayer: CALayer? {
        panel?.destinationLayer
    }

    var glassMask: CALayer?
    var sourceMask: CALayer?
    var destinationMask: CALayer?
    var isAnimatingSlide = false
    var contents: [WindowHandle: [Content]] = [:]
    var destinationRanks: [WindowToken: Int] = [:]
    var trailing: TrailingWorkspace?
    private(set) var isWarming = false
    var warmedSource: [Item] = []
    var warmedItems: [Item] = []
    var washedOutApps: Set<pid_t> = []
    var onWarmupFinished: @MainActor () -> Void = {}
    var onFrameAvailable: (@MainActor () -> Void)?

    var isVisible: Bool {
        panel?.isVisible == true
    }

    var presentedSourceSnapshot: Any? {
        sourceSnapshotLayer?.contents
    }

    init(
        ownedWindowRegistry: OwnedWindowRegistry,
        previewCapture: OverviewThumbnailCapture? = nil,
        backdrop: WorkspaceSwipeBackdrop = WorkspaceSwipeBackdrop(),
        hasCaptureAccess: @escaping @MainActor () -> Bool = { ScreenCapturePermissionMonitor.shared.isGranted },
        captureDisplay: (@MainActor (Monitor, CGRect) async -> CGImage?)? = nil,
        snapshotSleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping () -> TimeInterval = CACurrentMediaTime,
        freshnessTTL: TimeInterval = WorkspaceSwipePreview.defaultFreshnessTTL,
        dispatchNow: @escaping @MainActor () -> DispatchTime = { .now() }
    ) {
        self.dispatchNow = dispatchNow
        self.ownedWindowRegistry = ownedWindowRegistry
        self.now = now
        self.freshnessTTL = freshnessTTL
        self.hasCaptureAccess = hasCaptureAccess
        self.backdrop = backdrop
        self.snapshotSleep = snapshotSleep
        if let captureDisplay {
            self.captureDisplay = { monitor, frame, _ in
                await captureDisplay(monitor, frame)
            }
        } else {
            self.captureDisplay = { [ownedWindowRegistry] monitor, frame, windowIds in
                await WorkspaceSwipeDisplaySnapshot.capture(
                    monitor: monitor, frame: frame, registry: ownedWindowRegistry, windowIds: windowIds
                )
            }
        }
        capture = previewCapture ?? OverviewThumbnailCapture(
            consumer: .workspaceSwipe, hasCaptureAccess: hasCaptureAccess,
            adoptsProvisionalPreviews: false, maximumRetainedBytes: PreviewCaptureCoordinator.workspaceSwipeBudget
        )
        capture.onPreview = { [weak self] handle, frame in
            guard let self else { return }
            let fades = fadesNextPicture(of: handle)
            noteArrival(frame, for: handle)
            guard let frame else { return }
            staleWindows.remove(handle)
            updatePreview(frame, for: handle, fades: fades)
            if let notify = onFrameAvailable { Task { notify() } }
        }
        capture.onReadinessChange = { [weak self] in self?.captureReadinessChanged() }
    }

    isolated deinit {
        stop()
    }

    func remove(token: WindowToken) {
        freshness = freshness.filter { $0.key.token != token && $0.value.token != token }
        requestedSizes = requestedSizes.filter { $0.key.token != token }
        invalidateSourceSnapshot()
        staleWindows = staleWindows.filter { $0.token != token }
        capture.remove(token: token)
    }

    func begin(
        source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil,
        sourceWorkspace: WorkspaceDescriptor.ID? = nil, awaitsOutdatedDestination: Bool = false,
        allowsPlaceholders: Bool = false
    ) -> Bool {
        guard panel == nil, hasCaptureAccess() else { return false }
        guard let wallpaper = backdrop.cachedImage(for: monitor) ?? backdrop.image(for: monitor) else {
            backdrop.clear()
            return false
        }
        let scene = scaled(Scene(
            source: source, destination: destination, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: sourceWorkspace
        ), raising: false)
        dropExpiredIdleSource()
        if snapshotKey != scene.key { dropSourceSnapshot() }
        if allowsPlaceholders {
            if sourceSnapshotTask != nil || hasExpiredSnapshot { dropSourceSnapshot() }
        } else if needsRecapture(for: scene) { recaptureSource() }
        if !allowsPlaceholders, !snapshotState.isIdle, let deadline = contactDeadline, deadline < dispatchNow() {
            guard sourceSnapshotTask == nil else { return false }
            contactDeadline = nil
            sourceSnapshot = nil
            takeSourceSnapshot(monitor: monitor)
        }
        let sourceWindows = sourceSnapshot == nil ? scene.source : []
        let shown = sourceWindows + scene.destination
        guard scene.key.hasValidFrame,
              let frames = readyFrames(for: shown, scale: scene.windowScale, allowsPlaceholders: allowsPlaceholders),
              let presentation = pinFrames(shown, frames)
        else { return false }

        let missingSource = sourceWindows.count { frames[$0.handle] == nil && !washedOutApps.contains($0.token.pid) }
        let missingDestination = scene.destination.count {
            frames[$0.handle] == nil && !washedOutApps.contains($0.token.pid)
        }
        let outdated = awaitsOutdatedDestination && !allowsPlaceholders
            ? scene.destination.filter {
                frames[$0.handle] != nil && pictureAge(of: $0, scale: scene.windowScale) == .outdated
            } : []
        let pendingDisplay = sourceSnapshot == nil && sourceSnapshotTask != nil && !scene.destination.isEmpty
        let panel = WorkspaceSwipePreviewPanel(
            frame: scene.key.frame,
            waitingForSource: allowsPlaceholders ? 0 : max(missingSource, pendingDisplay ? 1 : 0),
            waitingForDestination: allowsPlaceholders ? 0 : missingDestination
        )
        panel.waitingForRefresh = Set(outdated.map { ObjectIdentifier($0.handle) })
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.root.contentsScale = scene.key.scale
        panel.root.preferredDynamicRange = .standard
        panel.root.addSublayer(makeWallpaperLayer(wallpaper, monitorFrame: scene.monitorFrame, frame: scene.key.frame))
        if let blurred = backdrop.cachedBlurredImage(for: monitor) {
            let glass = WorkspaceSwipeGlass(image: blurred, displayFrame: monitor.frame).makeLayer(in: scene.key.frame)
            glassMask = glass.mask
            panel.glassLayer = glass
        }
        installLayers(scene, panel: panel, frames: frames)
        self.panel = panel
        self.scene = scene
        self.presentation = presentation
        CATransaction.commit()
        if !allowsPlaceholders, snapshotKey != nil, !needsSourceWindows {
            staleWindows.formUnion(scene.source.lazy.map(\.handle))
            startRefreshing(monitor: monitor)
        }
        if let sourceSnapshot { traceDisplayPicture(sourceSnapshot, of: scene.source) }
        traceWindowPictures()

        ownedWindowRegistry.register(
            panel, surfaceId: "workspace-swipe-\(monitor.displayId)",
            policy: SurfacePolicy(
                kind: .workspaceSwipe, hitTestPolicy: .passthrough,
                capturePolicy: .excluded, suppressesManagedFocusRecovery: false
            )
        )
        panel.showIfReady()
        if !outdated.isEmpty { limitDestinationWait(of: panel) }
        return true
    }

    private func limitDestinationWait(of panel: WorkspaceSwipePreviewPanel) {
        destinationWaitTask = Task { [weak self, weak panel, snapshotSleep] in
            do { try await snapshotSleep(Self.outdatedDestinationDelay) } catch { return }
            guard let self, let panel, self.panel === panel, !panel.waitingForRefresh.isEmpty else { return }
            FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeOutdatedDestination")
            panel.waitingForRefresh.removeAll()
            panel.showIfReady()
        }
    }

    func replace(
        source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil,
        destinationWorkspace: WorkspaceDescriptor.ID? = nil,
        allowsPlaceholders: Bool = false, refreshesWindows: Bool = true, previousOffsets: (CGVector, CGVector)? = nil
    ) -> Bool {
        guard let panel, panel.isVisible, panel.replacement == nil, hasCaptureAccess()
        else { return false }
        let scene = scaled(Scene(
            source: source, destination: destination, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: nil
        ), raising: false)
        let returning = refreshesWindows && destinationWorkspace != nil
            && destinationWorkspace == sourceSnapshot?.key.workspace
            && !scene.destination.isEmpty
        let shown = returning ? scene.source : scene.source + scene.destination
        guard scene.key.hasValidFrame,
              let frames = readyFrames(for: shown, scale: scene.windowScale, allowsPlaceholders: allowsPlaceholders),
              let presentation = pinFrames(shown, frames)
        else { return false }

        let outgoing = trailing
        let carriedLayer = destinationLayer
        let previous = WorkspaceSwipePreviewPanel.Previous(snapshot: sourceSnapshot, presentation: self.presentation)
        dropSourceSnapshot(chaining: true)
        contents.removeAll()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime((previous, outgoing)) {} }
        if let previousOffsets {
            update(sourceOffset: previousOffsets.0, destinationOffset: previousOffsets.1)
        }
        outgoing?.layer.removeFromSuperlayer()
        outgoing?.silhouette?.removeFromSuperlayer()
        trailing = returning ? nil : TrailingWorkspace(
            source: sourceLayer, destination: carriedLayer,
            frames: previous.presentation, snapshot: previous.snapshot, silhouette: sourceMask
        )
        installLayers(scene, panel: panel, frames: frames, returning: returning ? previous : nil)
        if !returning, let carriedLayer {
            sourceLayer?.transform = carriedLayer.transform
            sourceMask?.transform = carriedLayer.transform
        }
        self.scene = scene
        self.presentation = presentation
        CATransaction.commit()
        traceWindowPictures()
        if refreshesWindows { reconcile(scene, includeSource: true, warming: false) }
        return true
    }

    private func pinFrames(
        _ items: [Item], _ frames: [WindowHandle: OverviewPreviewFrame]
    ) -> PreviewCaptureCoordinator.Presentation? {
        let presentation = capture.pinPresentation(items.compactMap { frames[$0.handle] })
        if presentation == nil {
            FallbackFiringRecorder.shared.note(.capture, "workspaceSwipePreviewBudget")
        }
        return presentation
    }

    private func installLayers(
        _ scene: Scene, panel: WorkspaceSwipePreviewPanel,
        frames: [WindowHandle: OverviewPreviewFrame], returning: WorkspaceSwipePreviewPanel.Previous? = nil
    ) {
        let source = sourceSnapshot == nil ? scene.source : []
        var ranks = source.count > 1 || scene.destination.count > 1
            ? SkyLight.shared.onScreenWindowRanksFrontToBack() : [:]
        for item in source {
            if let rank = destinationRanks[item.token], let id = UInt32(exactly: item.token.windowId) {
                ranks[id] = rank
            }
        }
        destinationRanks.removeAll(keepingCapacity: true)
        let layout = LayerLayout(
            frame: scene.key.frame, scale: scene.windowScale, ranks: ranks
        )
        let sourceLayer: CALayer
        if let snapshot = sourceSnapshot {
            sourceLayer = CALayer()
            sourceLayer.frame = CGRect(origin: .zero, size: scene.key.frame.size)
            sourceLayer.masksToBounds = true
            sourceLayer.sublayers = makeSourceSnapshotLayers(snapshot, items: scene.source)
            sourceSnapshotLayer = sourceLayer.sublayers?.last
        } else {
            sourceLayer = makeWorkspaceLayer(items: source, source: true, layout: layout, frames: frames)
        }
        let destinationLayer = makeWorkspaceLayer(
            items: scene.destination, source: false, layout: layout, frames: frames
        )
        destinationLayer.isHidden = true
        panel.install(
            sourceLayer,
            destinationLayer,
            returning: returning,
            count: scene.destination.count,
            trailing: trailing?.layer
        )
        installSilhouettes(scene, frames: frames, snapshot: sourceSnapshot)
    }

    private func adoptSourceSnapshot(_ snapshot: SourceSnapshot) {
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

    func update(
        sourceOffset: CGVector, destinationOffset: CGVector, animation: WorkspaceSwipeSlideAnimator? = nil
    ) {
        guard let scale = scene?.key.scale,
              sourceOffset.dx.isFinite, sourceOffset.dy.isFinite,
              destinationOffset.dx.isFinite, destinationOffset.dy.isFinite
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        moveLayers(source: sourceOffset, destination: destinationOffset, scale: scale, animation: animation)
        CATransaction.commit()
    }

    func stop() {
        onFrameAvailable = nil
        isWarming = false
        destinationWaitTask?.cancel()
        destinationWaitTask = nil
        let previous = presentation
        let outgoing = trailing
        trailing = nil
        let snapshot = sourceSnapshotLayer == nil ? nil : sourceSnapshot
        dropSourceSnapshot()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let replacement = panel?.replacement?.previous
        CATransaction.setCompletionBlock { withExtendedLifetime((previous, snapshot, replacement, outgoing)) {} }
        if let panel {
            ownedWindowRegistry.unregister(panel)
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
        scene = nil
        glassMask = nil
        sourceMask = nil
        destinationMask = nil
        isAnimatingSlide = false
        presentation = nil
        contents.removeAll()
        destinationRanks.removeAll()
        capture.clear()
        CATransaction.commit()
    }

    func release() {
        stop()
        backdrop.release()
        capture.releaseCache(reason: .shutdown)
        freshness.removeAll()
        requestedSizes.removeAll()
        warmedSource.removeAll()
        warmedItems.removeAll()
        washedOutApps.removeAll()
    }
}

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

    private var needsSourceWindows: Bool {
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

    private func startRefreshing(monitor: Monitor) {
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

    private func takeSourceSnapshot(monitor: Monitor) {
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

    private func needsRecapture(for scene: Scene) -> Bool {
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

    private func scaled(_ scene: consuming Scene, raising: Bool) -> Scene {
        let fitting = scene.sharpBytes <= WorkspaceSwipeDisplaySnapshot.sharpSetBudget ? scene.key.scale : 1
        if !raising, let sessionScale, sessionScale.display == scene.key.scale {
            scene.windowScale = min(sessionScale.windows, fitting)
        } else {
            scene.windowScale = fitting
        }
        sessionScale = (scene.key.scale, scene.windowScale)
        return scene
    }

    private func prepareBackdrop(for monitor: Monitor) {
        if !backdrop.hasImage(for: monitor), hasCaptureAccess() { _ = backdrop.glass(for: monitor) }
    }

    private func reconcile(_ scene: Scene, includeSource: Bool, warming: Bool) {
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

    private func captureReadinessChanged() {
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

    private func isCurrent(_ handle: WindowHandle) -> Bool {
        guard let freshAfter else { return true }
        return (capture.previewCache[handle]?.capturedAt ?? 0) > freshAfter
    }

    private func readyFrames(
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

    private func updatePreview(_ frame: OverviewPreviewFrame, for handle: WindowHandle, fades: Bool) {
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
                if !content.isSource { panel?.receivedReturnFrame() }
            }
        }
    }
}
