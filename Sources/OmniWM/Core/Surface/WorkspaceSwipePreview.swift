// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import IOSurface
import QuartzCore

@MainActor
final class WorkspaceSwipePreview {
    struct Item {
        let handle: WindowHandle
        let token: WindowToken
        let frame: CGRect

        init(handle: WindowHandle, frame: CGRect) {
            self.handle = handle
            token = handle.token
            self.frame = frame
        }

        func captureRequest(backingScale: CGFloat) -> OverviewPreviewRequest {
            let scale = backingScale.isFinite ? max(1, backingScale) : 1
            return OverviewPreviewRequest(
                handle: handle,
                pixelWidth: Int(ceil(frame.width * scale)),
                pixelHeight: Int(ceil(frame.height * scale))
            )
        }
    }

    private final class Content {
        let layer = CALayer()
        var preview: OverviewPreviewFrame

        init(preview: OverviewPreviewFrame, frame: CGRect, scale: CGFloat) {
            self.preview = preview
            layer.frame = frame
            layer.contentsScale = scale
            layer.contentsGravity = .resize
            layer.contents = preview.surface
            layer.contentsRect = preview.contentsRect
        }

        func update(_ preview: OverviewPreviewFrame) {
            let previous = self.preview
            self.preview = preview
            CATransaction.setCompletionBlock { withExtendedLifetime(previous) {} }
            layer.contents = preview.surface
            layer.contentsRect = preview.contentsRect
        }
    }

    private let ownedWindowRegistry: OwnedWindowRegistry
    private let capture: OverviewThumbnailCapture
    let hasCaptureAccess: @MainActor () -> Bool
    private let backdrop: WorkspaceSwipeBackdrop
    private let captureDisplay: @MainActor (Monitor, CGRect) async -> CGImage?
    private let backingScale: @MainActor (Monitor) -> CGFloat
    private var requestedPixels: [WindowHandle: (width: Int, height: Int)] = [:]
    private var sourceSnapshot: CGImage?
    private(set) var sourceSnapshotLayer: CALayer?
    private(set) var sourceSnapshotTask: Task<Void, Never>?
    private var tokens: [WindowHandle: WindowToken] = [:]
    private var panel: WorkspaceSwipePreviewPanel?
    private(set) var sourceLayer: CALayer?
    private(set) var destinationLayer: CALayer?
    private var contents: [WindowHandle: [Content]] = [:]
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
        captureDisplay: (@MainActor (Monitor, CGRect) async -> CGImage?)? = nil,
        backingScale: (@MainActor (Monitor) -> CGFloat)? = nil
    ) {
        self.ownedWindowRegistry = ownedWindowRegistry
        self.hasCaptureAccess = hasCaptureAccess
        self.backdrop = backdrop
        self.backingScale = backingScale ?? { Self.nativeScale(for: $0) }
        self.captureDisplay = captureDisplay ?? { [ownedWindowRegistry] monitor, frame in
            await WorkspaceSwipeDisplaySnapshot.capture(monitor: monitor, frame: frame, registry: ownedWindowRegistry)
        }
        capture = previewCapture ?? OverviewThumbnailCapture(
            consumer: .workspaceSwipe,
            hasCaptureAccess: hasCaptureAccess,
            adoptsProvisionalPreviews: false,
            maximumRetainedBytes: 512 * 1_024 * 1_024
        )
        capture.onPreview = { [weak self] handle, frame in
            self?.updatePreview(frame, for: handle)
        }
        capture.onReadinessChange = { [weak self] in self?.finishWarmupIfReady() }
    }

    isolated deinit {
        stop()
    }

    func remove(token: WindowToken) {
        tokens = tokens.filter { $0.value != token && $0.key.token != token }
        requestedPixels = requestedPixels.filter { $0.key.token != token }
        capture.remove(token: token)
    }

    func prepare(source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil) {
        reconcile(
            source: source,
            destination: destination,
            monitor: monitor,
            workingFrame: workingFrame,
            warming: false
        )
    }

    func warm(source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil) {
        guard panel == nil else { return }
        reconcile(source: source, destination: destination, monitor: monitor, workingFrame: workingFrame, warming: true)
    }

    func warmIfMissing(source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil) {
        guard panel == nil else { return }
        reconcile(
            source: source,
            destination: destination,
            monitor: monitor,
            workingFrame: workingFrame,
            warming: true,
            refreshStale: false
        )
    }

    func captureSource(monitor: Monitor, workingFrame: CGRect? = nil) {
        dropSourceSnapshot()
        guard panel == nil, hasCaptureAccess() else { return }
        let frame = workingFrame ?? monitor.visibleFrame
        sourceSnapshotTask = Task { [weak self, captureDisplay] in
            let image = await captureDisplay(monitor, frame)
            guard let self, !Task.isCancelled else { return }
            sourceSnapshotTask = nil
            sourceSnapshot = image
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sourceSnapshotLayer?.contents = image
            CATransaction.commit()
        }
    }

    func freezeSource() {
        sourceSnapshotTask?.cancel()
        sourceSnapshotTask = nil
    }

    private func dropSourceSnapshot() {
        freezeSource()
        sourceSnapshot = nil
        sourceSnapshotLayer = nil
    }

    func prefetch(shown: [Item], upcoming: [Item], monitor: Monitor, workingFrame: CGRect? = nil) {
        let frame = workingFrame ?? monitor.visibleFrame
        let missing = upcoming.filter { $0.frame.intersects(frame) && capture.preview(for: $0.handle) == nil }
        guard panel != nil, !missing.isEmpty else { return }
        reconcile(
            source: shown, destination: missing, monitor: monitor, workingFrame: frame, warming: false,
            firstFrameHandles: Set(missing.map(\.handle))
        )
    }

    private func reconcile(
        source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect?, warming: Bool,
        refreshStale: Bool = true,
        firstFrameHandles: Set<WindowHandle> = []
    ) {
        isWarming = false
        let frame = workingFrame ?? monitor.visibleFrame
        let items = (source + destination).filter { $0.frame.intersects(frame) }
        if !backdrop.hasImage(for: monitor), hasCaptureAccess() { _ = backdrop.image(for: monitor) }
        let represented = Set(items.map(\.handle))
        for item in items where tokens[item.handle] != nil && tokens[item.handle] != item.handle.token {
            capture.remove(handle: item.handle)
            requestedPixels.removeValue(forKey: item.handle)
        }
        tokens = Dictionary(items.map { ($0.handle, $0.handle.token) }, uniquingKeysWith: { _, latest in latest })
        let scale = Self.captureScale(
            for: items, backingScale: backingScale(monitor), byteBudget: capture.maximumRetainedBytes / 2
        )
        isWarming = warming
        let candidates = items.map { $0.captureRequest(backingScale: scale) }
        let requested = warming
            ? candidates.filter { needsWarmCapture($0, refreshStale: refreshStale) }
            : candidates
        for request in requested { requestedPixels[request.handle] = (request.pixelWidth, request.pixelHeight) }
        capture.reconcile(
            represented: represented,
            visible: requested,
            retainingUnrepresentedPreviews: true,
            firstFrameOnly: warming,
            firstFrameHandles: firstFrameHandles
        )
    }

    private func finishWarmupIfReady() {
        guard isWarming, !capture.hasPendingFirstFrames else { return }
        isWarming = false
        capture.clear()
    }

    func begin(source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil) -> Bool {
        guard panel == nil, hasCaptureAccess() else { return false }
        guard let wallpaperImage = backdrop.image(for: monitor) else {
            backdrop.clear()
            return false
        }
        let frame = workingFrame ?? monitor.visibleFrame
        let source = source.filter { $0.frame.intersects(frame) }
        let destination = destination.filter { $0.frame.intersects(frame) }
        guard (source + destination).allSatisfy({
            tokens[$0.handle] == $0.handle.token && capture.preview(for: $0.handle) != nil
        }) else { return false }

        let panel = WorkspaceSwipePreviewPanel(frame: frame)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: frame.size)
        root.masksToBounds = true
        let view = NSView(frame: root.frame)
        view.wantsLayer = true
        view.layer = root
        panel.contentView = view

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = backingScale(monitor)
        root.addSublayer(makeWallpaperLayer(wallpaperImage, monitor: monitor, frame: frame))
        let sourceLayer = makeWorkspaceLayer(source, frame: frame, scale: scale)
        let destinationLayer = makeWorkspaceLayer(destination, frame: frame, scale: scale)
        destinationLayer.isHidden = true
        sourceSnapshotLayer = makeSourceSnapshotLayer(
            in: sourceLayer, mask: makeWorkspaceLayer(source, frame: frame, scale: scale)
        )
        root.addSublayer(sourceLayer)
        root.addSublayer(destinationLayer)
        self.sourceLayer = sourceLayer
        self.destinationLayer = destinationLayer
        self.panel = panel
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
        panel.orderFrontRegardless()
        return true
    }

    func replace(source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect? = nil) -> Bool {
        guard let root = panel?.contentView?.layer, hasCaptureAccess() else { return false }
        let frame = workingFrame ?? monitor.visibleFrame
        let source = source.filter { $0.frame.intersects(frame) }
        let destination = destination.filter { $0.frame.intersects(frame) }
        guard (source + destination).allSatisfy({ capture.preview(for: $0.handle) != nil }) else { return false }
        reconcile(source: source, destination: destination, monitor: monitor, workingFrame: frame, warming: false)
        guard (source + destination).allSatisfy({
            tokens[$0.handle] == $0.handle.token && capture.preview(for: $0.handle) != nil
        }) else { return false }

        let previous = contents.values.flatMap { $0.map(\.preview) }
        dropSourceSnapshot()
        contents.removeAll()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime(previous) {} }
        let scale = backingScale(monitor)
        let sourceLayer = makeWorkspaceLayer(source, frame: frame, scale: scale)
        let destinationLayer = makeWorkspaceLayer(destination, frame: frame, scale: scale)
        destinationLayer.isHidden = true
        self.sourceLayer?.removeFromSuperlayer()
        self.destinationLayer?.removeFromSuperlayer()
        root.addSublayer(sourceLayer)
        root.addSublayer(destinationLayer)
        self.sourceLayer = sourceLayer
        self.destinationLayer = destinationLayer
        CATransaction.commit()
        return true
    }

    func update(sourceOffset: CGVector, destinationOffset: CGVector) {
        guard panel != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sourceLayer?.setAffineTransform(CGAffineTransform(translationX: sourceOffset.dx, y: sourceOffset.dy))
        destinationLayer?.setAffineTransform(CGAffineTransform(
            translationX: destinationOffset.dx,
            y: destinationOffset.dy
        ))
        destinationLayer?.isHidden = false
        CATransaction.commit()
    }

    func stop() {
        isWarming = false
        dropSourceSnapshot()
        let previous = contents.values.flatMap { $0.map(\.preview) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime(previous) {} }
        if let panel {
            ownedWindowRegistry.unregister(panel)
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
        sourceLayer = nil
        destinationLayer = nil
        contents.removeAll()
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
    static let previewRefreshInterval: CFTimeInterval = 10

    static func captureScale(for items: [Item], backingScale: CGFloat, byteBudget: Int) -> CGFloat {
        let native = backingScale.isFinite ? max(1, backingScale) : 1
        guard native > 1 else { return 1 }
        let bytes = items.reduce(0) { total, item in
            let request = item.captureRequest(backingScale: native)
            return total + request.pixelWidth * request.pixelHeight * 4
        }
        return bytes <= byteBudget ? native : 1
    }

    fileprivate func needsWarmCapture(_ request: OverviewPreviewRequest, refreshStale: Bool) -> Bool {
        guard capture.preview(for: request.handle) != nil, let age = capture.previewAge(for: request.handle) else {
            return true
        }
        if let last = requestedPixels[request.handle],
           request.pixelWidth > last.width || request.pixelHeight > last.height
        {
            return true
        }
        return refreshStale && age > Self.previewRefreshInterval
    }

    private func makeWorkspaceLayer(_ items: [Item], frame: CGRect, scale: CGFloat) -> CALayer {
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: frame.size)
        layer.masksToBounds = true
        for item in items {
            guard let preview = capture.preview(for: item.handle) else { continue }
            let content = Content(
                preview: preview,
                frame: item.frame.offsetBy(dx: -frame.minX, dy: -frame.minY),
                scale: scale
            )
            contents[item.handle, default: []].append(content)
            layer.addSublayer(content.layer)
        }
        return layer
    }

    private func makeSourceSnapshotLayer(in sourceLayer: CALayer, mask: CALayer) -> CALayer {
        let layer = CALayer()
        layer.frame = sourceLayer.bounds
        layer.contentsGravity = .resize
        layer.contents = sourceSnapshot
        layer.mask = mask
        sourceLayer.addSublayer(layer)
        return layer
    }

    private func makeWallpaperLayer(_ image: CGImage, monitor: Monitor, frame: CGRect) -> CALayer {
        let layer = CALayer()
        layer.frame = monitor.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        layer.contentsGravity = .resizeAspectFill
        layer.contents = image
        return layer
    }

    private func updatePreview(_ frame: OverviewPreviewFrame?, for handle: WindowHandle) {
        guard let frame, tokens[handle] == handle.token, let layers = contents[handle] else { return }
        for content in layers {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.update(frame)
            CATransaction.commit()
        }
    }

    private static func nativeScale(for monitor: Monitor) -> CGFloat {
        NSScreen.screens.first(where: { $0.displayId == monitor.displayId })?.backingScaleFactor ?? 1
    }
}

@MainActor
private final class WorkspaceSwipePreviewPanel: NSPanel {
    init(frame: CGRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        ignoresMouseEvents = true
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }
}
