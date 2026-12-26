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
    private let captureDisplay: @MainActor (Monitor, CGRect, Set<Int>) async -> WorkspaceSwipeDisplaySnapshot.Picture?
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
    private var sourceSnapshotLayer: CALayer?
    private(set) var sourceSnapshotTask: Task<Void, Never>?
    private var slowSnapshotTask: Task<Void, Never>?
    private(set) var destinationWaitTask: Task<Void, Never>?
    private var scene: Scene?
    private(set) var sessionScale: (display: CGFloat, windows: CGFloat)?
    private var presentation: PreviewCaptureCoordinator.Presentation?
    private(set) var panel: WorkspaceSwipePreviewPanel?
    private(set) var sourceLayer: CALayer?
    private(set) var destinationLayer: CALayer?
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
        freshnessTTL: TimeInterval = WorkspaceSwipePreview.defaultFreshnessTTL
    ) {
        self.ownedWindowRegistry = ownedWindowRegistry
        self.now = now
        self.freshnessTTL = freshnessTTL
        self.hasCaptureAccess = hasCaptureAccess
        self.backdrop = backdrop
        self.snapshotSleep = snapshotSleep
        if let captureDisplay {
            self.captureDisplay = { monitor, frame, _ in
                await captureDisplay(monitor, frame).map { .init(image: $0, windowFrames: []) }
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
        capture.onPreview = { [weak self] handle, frame in self?.updatePreview(frame, for: handle) }
        capture.onReadinessChange = { [weak self] in self?.finishWarmupIfReady() }
    }

    isolated deinit {
        stop()
    }

    func remove(token: WindowToken) {
        freshness = freshness.filter { $0.key.token != token && $0.value.token != token }
        requestedSizes = requestedSizes.filter { $0.key.token != token }
        invalidateSourceSnapshot()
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
        let snapshot = sourceSnapshot
        let sourceWindows = snapshot == nil ? scene.source : []
        let visible = sourceWindows + scene.destination
        guard scene.key.hasValidFrame,
              let frames = readyFrames(for: visible, scale: scene.windowScale, allowsPlaceholders: allowsPlaceholders),
              let presentation = pinFrames(visible, frames)
        else { return false }

        let frame = scene.key.frame
        let outdated = awaitsOutdatedDestination
            ? scene.destination.filter { pictureAge(of: $0, scale: scene.windowScale) == .outdated } : []
        let panel = WorkspaceSwipePreviewPanel(
            frame: frame, waitingFor: allowsPlaceholders || snapshotKey == nil ? [] : sourceWindows,
            destination: outdated
        )
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: frame.size)
        root.masksToBounds = true
        root.contentsScale = scene.key.scale
        root.preferredDynamicRange = .standard
        let view = NSView(frame: root.frame)
        view.wantsLayer = true
        view.layer = root
        panel.contentView = view

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.addSublayer(makeWallpaperLayer(wallpaper, monitorFrame: scene.monitor.frame, frame: frame))
        if let blurred = backdrop.cachedBlurredImage(for: monitor) {
            let glass = WorkspaceSwipeGlass(image: blurred, displayFrame: monitor.frame).makeLayer(in: frame)
            glassMask = glass.mask
            root.addSublayer(glass)
        }
        installLayers(scene, root: root, frames: frames, snapshot: snapshot)
        self.panel = panel
        self.scene = scene
        self.presentation = presentation
        CATransaction.commit()
        if let snapshot { traceDisplayPicture(snapshot, of: scene.source) }
        traceWindowPictures()

        ownedWindowRegistry.register(
            panel,
            surfaceId: "workspace-swipe-\(monitor.displayId)",
            policy: SurfacePolicy(
                kind: .workspaceSwipe,
                hitTestPolicy: .passthrough,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )
        panel.showIfReady()
        if !outdated.isEmpty { limitDestinationWait(of: panel) }
        return true
    }

    private func limitDestinationWait(of panel: WorkspaceSwipePreviewPanel) {
        destinationWaitTask = Task { [weak self, weak panel, snapshotSleep] in
            do { try await snapshotSleep(Self.outdatedDestinationDelay) } catch { return }
            guard let self, let panel, self.panel === panel, panel.awaitsDestination else { return }
            FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeOutdatedDestination")
            if panel.showWithoutRefreshingDestination() { freezeSource() }
        }
    }

    func replace(
        source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil,
        allowsPlaceholders: Bool = false, previousOffsets: (CGVector, CGVector)? = nil
    ) -> Bool {
        guard isVisible, let root = panel?.contentView?.layer, hasCaptureAccess()
        else { return false }
        let scene = scaled(Scene(
            source: source, destination: destination, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: nil
        ), raising: false)
        let visible = scene.source + scene.destination
        guard scene.key.hasValidFrame,
              let frames = readyFrames(for: visible, scale: scene.windowScale, allowsPlaceholders: allowsPlaceholders),
              let presentation = pinFrames(visible, frames)
        else { return false }

        let previous = self.presentation
        let outgoing = trailing
        let snapshot = sourceSnapshot
        let carriedLayer = destinationLayer
        dropSourceSnapshot()
        contents.removeAll()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime((previous, snapshot, outgoing)) {} }
        if let previousOffsets {
            update(sourceOffset: previousOffsets.0, destinationOffset: previousOffsets.1)
        }
        outgoing?.layer.removeFromSuperlayer()
        outgoing?.silhouette?.removeFromSuperlayer()
        trailing = TrailingWorkspace(
            source: sourceLayer,
            destination: carriedLayer,
            frames: previous,
            snapshot: snapshot, silhouette: sourceMask
        )
        installLayers(scene, root: root, frames: frames, snapshot: nil)
        if let carriedLayer {
            sourceLayer?.transform = carriedLayer.transform
            sourceMask?.transform = carriedLayer.transform
        }
        self.scene = scene
        self.presentation = presentation
        CATransaction.commit()
        traceWindowPictures()
        if !allowsPlaceholders { reconcile(scene, includeSource: true, warming: false) }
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
        _ scene: Scene, root: CALayer,
        frames: [WindowHandle: OverviewPreviewFrame], snapshot: SourceSnapshot?
    ) {
        let source = snapshot == nil ? scene.source : []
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
        if let snapshot {
            sourceLayer = CALayer()
            sourceLayer.frame = CGRect(origin: .zero, size: scene.key.frame.size)
            sourceLayer.masksToBounds = true
            sourceLayer.sublayers = makeSourceSnapshotLayers(snapshot, items: scene.source)
            sourceSnapshotLayer = sourceLayer.sublayers?.last
        } else {
            sourceLayer = makeWorkspaceLayer(
                items: source, source: true, layout: layout, frames: frames
            )
        }
        let destinationLayer = makeWorkspaceLayer(
            items: scene.destination, source: false, layout: layout, frames: frames
        )
        destinationLayer.isHidden = true
        if self.sourceLayer !== trailing?.layer { self.sourceLayer?.removeFromSuperlayer() }
        self.destinationLayer?.removeFromSuperlayer()
        root.addSublayer(sourceLayer)
        root.addSublayer(destinationLayer)
        self.sourceLayer = sourceLayer
        self.destinationLayer = destinationLayer
        installSilhouettes(scene, frames: frames, snapshot: snapshot)
    }

    private func adoptSourceSnapshot(_ snapshot: SourceSnapshot, for scene: Scene) {
        guard let sourceLayer, let presentation else { return }
        var previous: [OverviewPreviewFrame] = []
        for handle in Array(contents.keys) {
            contents[handle]?.removeAll { content in
                guard content.isSource else { return false }
                if let preview = content.preview { previous.append(preview) }
                return true
            }
            if contents[handle]?.isEmpty == true { contents[handle] = nil }
        }
        let layers = makeSourceSnapshotLayers(snapshot, items: scene.source)
        let retirement = RetiredFrames(previous, presentation: presentation)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime(retirement) {} }
        sourceLayer.sublayers = layers
        sourceMask?.sublayers = WorkspaceSwipeGlass.makeSilhouette(
            of: scene.source.map(\.frame), in: scene.key.frame
        ).sublayers
        sourceSnapshotLayer = layers.last
        CATransaction.commit()
        traceDisplayPicture(snapshot, of: scene.source)
        panel?.showWithSourceSnapshot()
        reconcile(scene, includeSource: false, warming: false)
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
        CATransaction.setCompletionBlock { withExtendedLifetime((previous, snapshot, outgoing)) {} }
        if let panel {
            ownedWindowRegistry.unregister(panel)
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
        scene = nil
        sourceLayer = nil
        destinationLayer = nil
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
    func prepare(
        source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil
    ) {
        let scene = scaled(Scene(
            source: source, destination: destination, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: nil
        ), raising: false)
        prepareBackdrop(for: monitor)
        reconcile(scene, includeSource: sourceSnapshotLayer == nil, warming: false)
    }

    func startPresentationCaptures() {
        guard let scene else { return }
        reconcile(scene, includeSource: sourceSnapshotLayer == nil, warming: false)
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
        snapshotKey = key
        snapshotState.monitor = monitor
        snapshotState.unplacedWindowIds = unplacedWindowIds
        let windowIds = snapshotState.windowIds(for: items)
        sourceSnapshotTask = Task { [weak self, captureDisplay] in
            guard !Task.isCancelled else { return }
            guard let reservation = self?.capture.reserveSnapshot(bytes: key.estimatedBytes) else {
                FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeSnapshotBudget")
                self?.sourceSnapshotUnavailable(for: key)
                return
            }
            let picture = await captureDisplay(monitor, key.frame, windowIds)
            guard let self, !Task.isCancelled, snapshotKey == key else { return }
            if hasStaleContactCapture {
                recaptureSource()
                return
            }
            guard let picture, case let image = picture.image, key.covers(image),
                  reservation.resize(to: image.bytesPerRow * image.height)
            else {
                _ = reservation.resize(to: 0)
                sourceSnapshotUnavailable(for: key)
                return
            }
            sourceSnapshotTask = nil
            let snapshot = SourceSnapshot(
                key: key, image: image, windowFrames: picture.windowFrames, reservation: reservation
            )
            guard !isVisible else { return }
            sourceSnapshot = snapshot
            snapshotState.capturedAt = now()
            compareSourcePictures(with: snapshot)
            if let scene, scene.key == key {
                adoptSourceSnapshot(snapshot, for: scene)
            }
        }
        warmSourceIfSlow(key)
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
        sourceSnapshotTask = nil
        warmSourceFallback()
    }

    private func warmSourceFallback() {
        let fallback = sourceFallback
        sourceFallback = nil
        if panel == nil, let fallback {
            reconcile(fallback, includeSource: true, warming: true)
        }
    }

    func freezeSource() {
        sourceSnapshotTask?.cancel()
        sourceSnapshotTask = nil
        slowSnapshotTask?.cancel()
        slowSnapshotTask = nil
        sourceFallback = nil
        panel?.cancelPendingReveal()
    }

    func dropSourceSnapshot() {
        freezeSource()
        snapshotState = SnapshotState()
        snapshotKey = nil
        sourceSnapshot = nil
        sourceSnapshotLayer = nil
    }

    func prefetch(shown: [Item], upcoming: [Item], monitor: Monitor, workingFrame: CGRect? = nil) {
        guard panel != nil else { return }
        let scene = scaled(Scene(
            source: shown.filter { contents[$0.handle] != nil }, destination: upcoming,
            monitor: monitor, workingFrame: workingFrame, sourceWorkspace: nil
        ), raising: false)
        let shownScale = self.scene?.windowScale ?? scene.windowScale
        let live = scene.requests(for: scene.source, scale: max(shownScale, scene.windowScale))
        let next = scene.requests(for: scene.destination)
        capture.discardInsufficientPreviews(for: next + live)
        let liveHandles = Set(live.map(\.handle))
        let missing = next.filter { needsRefresh($0) }
        let refreshing = Set(missing.map(\.handle)).subtracting(liveHandles)
        noteRequestedSizes(for: scene.source + scene.destination)
        isReconciling = true
        defer { isReconciling = false }
        capture.reconcile(
            represented: liveHandles.union(next.map(\.handle)),
            visible: missing + live,
            retainingUnrepresentedPreviews: true,
            firstFrameHandles: refreshing,
            refreshing: refreshing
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
        let visible = destination + scene.requests(for: scene.source)
        capture.discardInsufficientPreviews(for: visible)
        let requests = includeSource ? visible : destination
        noteRequestedSizes(for: scene.destination + (includeSource ? scene.source : []))
        let requested = warming ? requests.filter { needsRefresh($0) || hasResized($0.handle) } : requests
        isWarming = warming
        isReconciling = true
        defer { isReconciling = false }
        capture.reconcile(
            represented: Set(requests.map(\.handle)),
            visible: requested,
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: warming,
            refreshing: warming ? Set(requested.map(\.handle)) : []
        )
    }

    private func finishWarmupIfReady() {
        guard isWarming, !capture.hasPendingFirstFrames else { return }
        isWarming = false
        capture.clear()
        onWarmupFinished()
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

    private func readyFrames(
        for items: [Item], scale: CGFloat, allowsPlaceholders: Bool = false
    ) -> [WindowHandle: OverviewPreviewFrame]? {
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
            if allowsPlaceholders, pictureAge(of: item, scale: scale) == .outdated { continue }
            guard let frame = capture.preview(satisfying: request) else {
                if allowsPlaceholders { continue }
                return nil
            }
            result[item.handle] = frame
        }
        return result
    }

    private func updatePreview(_ frame: OverviewPreviewFrame?, for handle: WindowHandle) {
        let fades = fadesNextPicture(of: handle)
        noteArrival(frame, for: handle)
        guard let frame, let presentation, let layers = contents[handle],
              !washedOutApps.contains(handle.token.pid) else { return }
        for content in layers where content.request.token == handle.token && frame.covers(content.request) {
            guard content.preview !== frame, !content.isSource || !isVisible else { continue }
            presentation.retainAdmitted(frame)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.update(frame, presentation: presentation, fades: fades)
            CATransaction.commit()
            if panel?.showAfterRefreshing(handle, isSource: content.isSource) == true { freezeSource() }
        }
    }
}
