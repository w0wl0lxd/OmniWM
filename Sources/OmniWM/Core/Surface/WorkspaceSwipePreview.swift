// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class WorkspaceSwipePreview {
    private struct Scene {
        let key: WorkspaceSwipeDisplaySnapshot.Key
        let monitorFrame: CGRect
        let source: [Item]
        let destination: [Item]
        var windowScale: CGFloat

        init(
            source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect?,
            sourceWorkspace: WorkspaceDescriptor.ID?
        ) {
            let key = WorkspaceSwipeDisplaySnapshot.Key(
                monitor: monitor,
                frame: workingFrame,
                workspace: sourceWorkspace
            )
            self.key = key
            monitorFrame = monitor.frame
            self.source = source.filter { $0.frame.intersects(key.frame) }
            self.destination = destination.filter { $0.frame.intersects(key.frame) }
            windowScale = key.scale
        }

        var sharpBytes: Int {
            var bytes = key.estimatedBytes
            var sizes: [WindowHandle: CGSize] = [:]
            for item in source + destination {
                let previous = sizes[item.handle] ?? .zero
                sizes[item.handle] = CGSize(
                    width: max(previous.width, item.frame.width), height: max(previous.height, item.frame.height)
                )
            }
            for size in sizes.values {
                let cost = WorkspaceSwipeDisplaySnapshot.estimatedBytes(
                    of: CGRect(origin: .zero, size: size), scale: key.scale
                )
                guard cost <= Int.max - bytes else { return .max }
                bytes += cost
            }
            return bytes
        }

        func requests(for items: [Item], scale: CGFloat? = nil) -> [OverviewPreviewRequest] {
            items.compactMap {
                guard $0.handle.token == $0.token else { return nil }
                return $0.captureRequest(backingScale: scale ?? windowScale)
            }
        }
    }

    private let ownedWindowRegistry: OwnedWindowRegistry
    private let capture: OverviewThumbnailCapture
    let hasCaptureAccess: @MainActor () -> Bool
    let backdrop: WorkspaceSwipeBackdrop
    private let captureDisplay: @MainActor (Monitor, CGRect) async -> CGImage?
    private var sourceSnapshot: SourceSnapshot?
    private var snapshotKey: WorkspaceSwipeDisplaySnapshot.Key?
    private var sourceFallback: Scene?
    private var sourceSnapshotLayer: CALayer?
    private(set) var sourceSnapshotTask: Task<Void, Never>?
    private var scene: Scene?
    private var sessionScale: (display: CGFloat, windows: CGFloat)?
    private var presentation: PreviewCaptureCoordinator.Presentation?
    private(set) var panel: WorkspaceSwipePreviewPanel?
    private(set) var sourceLayer: CALayer?
    private(set) var destinationLayer: CALayer?
    var contents: [WindowHandle: [Content]] = [:]
    var destinationRanks: [WindowToken: Int] = [:]
    var trailing: TrailingWorkspace?
    private(set) var isWarming = false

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
        captureDisplay: (@MainActor (Monitor, CGRect) async -> CGImage?)? = nil
    ) {
        self.ownedWindowRegistry = ownedWindowRegistry
        self.hasCaptureAccess = hasCaptureAccess
        self.backdrop = backdrop
        self.captureDisplay = captureDisplay ?? { [ownedWindowRegistry] monitor, frame in
            await WorkspaceSwipeDisplaySnapshot.capture(monitor: monitor, frame: frame, registry: ownedWindowRegistry)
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
        capture.remove(token: token)
    }

    func begin(
        source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil,
        sourceWorkspace: WorkspaceDescriptor.ID? = nil
    ) -> Bool {
        guard panel == nil, hasCaptureAccess() else { return false }
        guard let wallpaper = backdrop.image(for: monitor) else {
            backdrop.clear()
            return false
        }
        let scene = scaled(Scene(
            source: source, destination: destination, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: sourceWorkspace
        ), raising: false)
        if snapshotKey != scene.key { dropSourceSnapshot() }
        let snapshot = sourceSnapshot
        let sourceWindows = snapshot == nil ? scene.source : []
        let visible = sourceWindows + scene.destination
        guard scene.key.hasValidFrame,
              let frames = readyFrames(for: visible, scale: scene.windowScale),
              let presentation = pinFrames(visible, frames)
        else { return false }

        let frame = scene.key.frame
        let panel = WorkspaceSwipePreviewPanel(frame: frame, waitingFor: snapshotKey == nil ? [] : sourceWindows)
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
        root.addSublayer(makeWallpaperLayer(wallpaper, monitorFrame: scene.monitorFrame, frame: frame))
        installLayers(scene, root: root, frames: frames, snapshot: snapshot)
        self.panel = panel
        self.scene = scene
        self.presentation = presentation
        CATransaction.commit()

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
        return true
    }

    func replace(source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil) -> Bool {
        guard isVisible, let root = panel?.contentView?.layer, hasCaptureAccess(),
              backdrop.image(for: monitor) != nil
        else { return false }
        let scene = scaled(Scene(
            source: source, destination: destination, monitor: monitor, workingFrame: workingFrame,
            sourceWorkspace: nil
        ), raising: false)
        let visible = scene.source + scene.destination
        guard scene.key.hasValidFrame,
              let frames = readyFrames(for: visible, scale: scene.windowScale),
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
        outgoing?.layer.removeFromSuperlayer()
        trailing = TrailingWorkspace(
            source: sourceLayer,
            destination: carriedLayer,
            frames: previous,
            snapshot: snapshot
        )
        installLayers(scene, root: root, frames: frames, snapshot: nil)
        if let carriedLayer { sourceLayer?.transform = carriedLayer.transform }
        self.scene = scene
        self.presentation = presentation
        CATransaction.commit()
        reconcile(scene, includeSource: true, warming: false)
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
            sourceLayer = makeSourceSnapshotLayer(snapshot)
            sourceSnapshotLayer = sourceLayer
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
    }

    private func adoptSourceSnapshot(_ snapshot: SourceSnapshot, for scene: Scene) {
        guard let sourceLayer, let presentation else { return }
        var previous: [OverviewPreviewFrame] = []
        for handle in Array(contents.keys) {
            contents[handle]?.removeAll { content in
                guard content.isSource else { return false }
                previous.append(content.preview)
                return true
            }
            if contents[handle]?.isEmpty == true { contents[handle] = nil }
        }
        let layer = makeSourceSnapshotLayer(snapshot)
        let retirement = RetiredFrames(previous, presentation: presentation)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime(retirement) {} }
        sourceLayer.sublayers = [layer]
        sourceSnapshotLayer = layer
        CATransaction.commit()
        panel?.showWithSourceSnapshot()
        reconcile(scene, includeSource: false, warming: false)
    }

    func update(sourceOffset: CGVector, destinationOffset: CGVector) {
        guard let scale = scene?.key.scale,
              sourceOffset.dx.isFinite, sourceOffset.dy.isFinite,
              destinationOffset.dx.isFinite, destinationOffset.dy.isFinite
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sourceLayer?.setAffineTransform(Self.translation(sourceOffset, scale: scale))
        destinationLayer?.setAffineTransform(Self.translation(destinationOffset, scale: scale))
        destinationLayer?.isHidden = false
        updateTrailing(source: sourceOffset, destination: destinationOffset, scale: scale)
        CATransaction.commit()
    }

    func stop() {
        isWarming = false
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
        presentation = nil
        contents.removeAll()
        destinationRanks.removeAll()
        capture.clear()
        CATransaction.commit()
    }

    func release() {
        stop()
        backdrop.clear()
        capture.releaseCache(reason: .shutdown)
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
        let pending = sourceSnapshotTask != nil && snapshotKey == scene.key
        sourceFallback = pending ? scene : nil
        reconcile(scene, includeSource: !pending && sourceSnapshot?.key != scene.key, warming: true)
    }

    func captureSource(
        monitor: Monitor, workingFrame: CGRect? = nil, sourceWorkspace: WorkspaceDescriptor.ID? = nil
    ) {
        guard panel == nil else { return }
        dropSourceSnapshot()
        guard hasCaptureAccess() else { return }
        let key = WorkspaceSwipeDisplaySnapshot.Key(monitor: monitor, frame: workingFrame, workspace: sourceWorkspace)
        snapshotKey = key
        sourceSnapshotTask = Task { [weak self, captureDisplay] in
            guard !Task.isCancelled else { return }
            guard let reservation = self?.capture.reserveSnapshot(bytes: key.estimatedBytes) else {
                FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeSnapshotBudget")
                self?.sourceSnapshotUnavailable(for: key)
                return
            }
            let image = await captureDisplay(monitor, key.frame)
            guard let self, !Task.isCancelled, snapshotKey == key else { return }
            guard let image, key.covers(image), reservation.resize(to: image.bytesPerRow * image.height) else {
                _ = reservation.resize(to: 0)
                sourceSnapshotUnavailable(for: key)
                return
            }
            sourceSnapshotTask = nil
            sourceFallback = nil
            let snapshot = SourceSnapshot(key: key, image: image, reservation: reservation)
            guard !isVisible else { return }
            sourceSnapshot = snapshot
            if let scene, scene.key == key {
                adoptSourceSnapshot(snapshot, for: scene)
            }
        }
    }

    private func sourceSnapshotUnavailable(for key: WorkspaceSwipeDisplaySnapshot.Key) {
        guard snapshotKey == key else { return }
        sourceSnapshotTask = nil
        let fallback = sourceFallback
        sourceFallback = nil
        if panel == nil, let fallback {
            reconcile(fallback, includeSource: true, warming: true)
        }
    }

    func freezeSource() {
        sourceSnapshotTask?.cancel()
        sourceSnapshotTask = nil
        sourceFallback = nil
        panel?.cancelPendingReveal()
    }

    private func dropSourceSnapshot() {
        freezeSource()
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
        let missing = next.filter { capture.preview(satisfying: $0) == nil }
        capture.reconcile(
            represented: liveHandles.union(next.map(\.handle)),
            visible: missing + live,
            retainingUnrepresentedPreviews: true,
            firstFrameHandles: Set(missing.map(\.handle)).subtracting(liveHandles)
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
        if !backdrop.hasImage(for: monitor), hasCaptureAccess() { _ = backdrop.image(for: monitor) }
    }

    private func reconcile(_ scene: Scene, includeSource: Bool, warming: Bool) {
        let destination = scene.requests(for: scene.destination)
        let visible = destination + scene.requests(for: scene.source)
        capture.discardInsufficientPreviews(for: visible)
        let requests = includeSource ? visible : destination
        let requested = warming ? requests.filter { capture.preview(satisfying: $0) == nil } : requests
        isWarming = warming
        capture.reconcile(
            represented: Set(requests.map(\.handle)),
            visible: requested,
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: warming
        )
    }

    private func finishWarmupIfReady() {
        guard isWarming, !capture.hasPendingFirstFrames else { return }
        isWarming = false
        capture.clear()
    }

    private func readyFrames(for items: [Item], scale: CGFloat) -> [WindowHandle: OverviewPreviewFrame]? {
        let requests = items.map { $0.captureRequest(backingScale: scale) }
        capture.discardInsufficientPreviews(for: requests)
        var result: [WindowHandle: OverviewPreviewFrame] = [:]
        result.reserveCapacity(items.count)
        for (item, request) in zip(items, requests) {
            guard item.token == request.token, let frame = capture.preview(satisfying: request) else { return nil }
            result[item.handle] = frame
        }
        return result
    }

    private func updatePreview(_ frame: OverviewPreviewFrame?, for handle: WindowHandle) {
        guard let frame, let presentation, let layers = contents[handle] else { return }
        for content in layers where content.request.token == handle.token && frame.covers(content.request) {
            guard content.preview !== frame, !content.isSource || !isVisible else { continue }
            presentation.retainAdmitted(frame)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.update(frame, presentation: presentation)
            CATransaction.commit()
            if content.isSource, panel?.showAfterRefreshing(handle) == true { freezeSource() }
        }
    }
}
