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
    let captureDisplay: @MainActor (Monitor, CGRect, Set<Int>) async -> CGImage?
    let snapshotSleep: @MainActor (Duration) async throws -> Void
    let now: () -> TimeInterval
    let freshnessTTL: TimeInterval
    var freshness: [WindowHandle: Freshness] = [:]
    var requestedSizes: [WindowHandle: CGSize] = [:]
    var isReconciling = false
    var snapshotState = SnapshotState()
    var sourceSnapshot: SourceSnapshot?
    var snapshotKey: WorkspaceSwipeDisplaySnapshot.Key?
    var sourceFallback: Scene?
    var snapshotWindowIds: Set<Int> = []
    var contactDeadline: DispatchTime?
    var refreshTimer: DispatchSourceTimer?
    var freshAfter: UInt64?
    var staleWindows: Set<WindowHandle> = []
    let dispatchNow: @MainActor () -> DispatchTime
    var sourceSnapshotLayer: CALayer?
    var sourceSnapshotTask: Task<Void, Never>?
    var slowSnapshotTask: Task<Void, Never>?
    private(set) var destinationWaitTask: Task<Void, Never>?
    var scene: Scene?
    var sessionScale: (display: CGFloat, windows: CGFloat)?
    var presentation: PreviewCaptureCoordinator.Presentation?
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
    var isWarming = false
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
        guard prepareSourceSnapshotForBegin(scene: scene, monitor: monitor, allowsPlaceholders: allowsPlaceholders)
        else { return false }

        let sourceWindows = sourceSnapshot == nil ? scene.source : []
        let shown = sourceWindows + scene.destination
        guard scene.key.hasValidFrame,
              let frames = readyFrames(for: shown, scale: scene.windowScale, allowsPlaceholders: allowsPlaceholders),
              let presentation = pinFrames(shown, frames)
        else { return false }

        let (panel, hasOutdatedDestination) = makePreviewPanel(
            for: scene,
            sourceWindows: sourceWindows,
            frames: frames,
            awaitsOutdatedDestination: awaitsOutdatedDestination,
            allowsPlaceholders: allowsPlaceholders
        )
        self.presentation = presentation
        mountInitialPanel(
            panel,
            scene: scene,
            monitor: monitor,
            wallpaper: wallpaper,
            frames: frames
        )
        finalizeBeginPresentation(
            panel: panel,
            scene: scene,
            monitor: monitor,
            allowsPlaceholders: allowsPlaceholders,
            hasOutdatedDestination: hasOutdatedDestination
        )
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
        let hasReturnFrames = scene.destination.contains { !washedOutApps.contains($0.token.pid) }
        let returning = refreshesWindows && destinationWorkspace != nil
            && destinationWorkspace == sourceSnapshot?.key.workspace
            && hasReturnFrames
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
            panel.teardown()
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
}

extension WorkspaceSwipePreview {
    func remove(token: WindowToken) {
        freshness = freshness.filter { $0.key.token != token && $0.value.token != token }
        requestedSizes = requestedSizes.filter { $0.key.token != token }
        invalidateSourceSnapshot()
        staleWindows = staleWindows.filter { $0.token != token }
        capture.remove(token: token)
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

    private func prepareSourceSnapshotForBegin(
        scene: Scene, monitor: Monitor, allowsPlaceholders: Bool
    ) -> Bool {
        dropExpiredIdleSource()
        if snapshotKey != scene.key { dropSourceSnapshot() }
        if allowsPlaceholders {
            if sourceSnapshotTask != nil || hasExpiredSnapshot { dropSourceSnapshot() }
        } else if needsRecapture(for: scene) {
            recaptureSource()
        }
        if !allowsPlaceholders, !snapshotState.isIdle, let deadline = contactDeadline, deadline < dispatchNow() {
            guard sourceSnapshotTask == nil else { return false }
            contactDeadline = nil
            sourceSnapshot = nil
            takeSourceSnapshot(monitor: monitor)
        }
        return true
    }

    private func makePreviewPanel(
        for scene: Scene,
        sourceWindows: [Item],
        frames: [WindowHandle: OverviewPreviewFrame],
        awaitsOutdatedDestination: Bool,
        allowsPlaceholders: Bool
    ) -> (panel: WorkspaceSwipePreviewPanel, hasOutdatedDestination: Bool) {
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
        return (panel, !outdated.isEmpty)
    }

    private func mountInitialPanel(
        _ panel: WorkspaceSwipePreviewPanel,
        scene: Scene,
        monitor: Monitor,
        wallpaper: CGImage,
        frames: [WindowHandle: OverviewPreviewFrame]
    ) {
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
        CATransaction.commit()
    }

    private func finalizeBeginPresentation(
        panel: WorkspaceSwipePreviewPanel,
        scene: Scene,
        monitor: Monitor,
        allowsPlaceholders: Bool,
        hasOutdatedDestination: Bool
    ) {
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
        if hasOutdatedDestination { limitDestinationWait(of: panel) }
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
        let returnCount = returning == nil ? 0 : scene.destination.count { !washedOutApps.contains($0.token.pid) }
        panel.install(
            sourceLayer,
            destinationLayer,
            returning: returning,
            count: returnCount,
            trailing: trailing?.layer
        )
        if returning != nil {
            swap(&sourceMask, &destinationMask)
            sourceMask?.isHidden = false
        } else {
            installSilhouettes(scene, frames: frames, snapshot: sourceSnapshot)
        }
    }
}
