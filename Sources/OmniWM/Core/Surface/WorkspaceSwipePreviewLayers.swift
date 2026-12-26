// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import IOSurface
import QuartzCore

extension WorkspaceSwipePreview {
    struct SourceSnapshot: Sendable {
        let key: WorkspaceSwipeDisplaySnapshot.Key
        let image: CGImage
        let windowFrames: [CGRect]
        let reservation: PreviewCaptureCoordinator.Reservation
    }

    struct Scene {
        let key: WorkspaceSwipeDisplaySnapshot.Key
        let monitor: Monitor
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
            self.monitor = monitor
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

    @MainActor
    final class TrailingWorkspace {
        let layer: CALayer
        let silhouette: CALayer?
        let separation: CGVector
        private let frames: PreviewCaptureCoordinator.Presentation?
        private let snapshot: SourceSnapshot?

        init?(
            source: CALayer?, destination: CALayer?, frames: PreviewCaptureCoordinator.Presentation?,
            snapshot: SourceSnapshot?, silhouette: CALayer?
        ) {
            guard let source, let destination, !destination.isHidden,
                  source.frame.intersects(source.bounds)
            else { return nil }
            layer = source
            self.silhouette = silhouette
            self.frames = frames
            self.snapshot = snapshot
            let start = source.affineTransform()
            let end = destination.affineTransform()
            separation = CGVector(dx: start.tx - end.tx, dy: start.ty - end.ty)
        }
    }

    func updateTrailing(source: CGVector, destination: CGVector, scale: CGFloat, animating: Bool = false) {
        guard let trailing else { return }
        let stride = CGVector(dx: source.dx - destination.dx, dy: source.dy - destination.dy)
        let offset = CGVector(dx: source.dx + stride.dx, dy: source.dy + stride.dy)
        let bounds = trailing.layer.bounds
        if stride.dx * trailing.separation.dx + stride.dy * trailing.separation.dy > 0,
           animating || bounds.offsetBy(dx: offset.dx, dy: offset.dy).intersects(bounds)
        {
            trailing.layer.setAffineTransform(Self.translation(offset, scale: scale))
            trailing.silhouette?.transform = trailing.layer.transform
        } else {
            self.trailing = nil
            CATransaction.setCompletionBlock { withExtendedLifetime(trailing) {} }
            trailing.layer.removeFromSuperlayer()
            trailing.silhouette?.removeFromSuperlayer()
        }
    }

    struct Item {
        let handle: WindowHandle
        let token: WindowToken
        let frame: CGRect
        let floating: Bool
        let focusRank: Int?

        init(handle: WindowHandle, frame: CGRect, floating: Bool = false, focusRank: Int? = nil) {
            self.floating = floating
            self.focusRank = focusRank
            self.handle = handle
            token = handle.token
            self.frame = frame
        }

        func captureRequest(backingScale: CGFloat) -> OverviewPreviewRequest {
            let pixels = WorkspaceSwipeDisplaySnapshot.pixelSize(
                of: frame, scale: WorkspaceSwipeDisplaySnapshot.captureScale(backingScale)
            )
            return OverviewPreviewRequest(
                handle: handle,
                pixelWidth: pixels.width,
                pixelHeight: pixels.height
            )
        }
    }

    @MainActor
    final class Content {
        static let refreshFadeKey = "workspace-slide-refresh"
        private static let refreshFadeDuration: TimeInterval = 0.12

        let layer = CALayer()
        let shadow: CALayer
        let request: OverviewPreviewRequest
        let isSource: Bool
        private(set) var preview: OverviewPreviewFrame?

        init(
            preview: OverviewPreviewFrame?, request: OverviewPreviewRequest, isSource: Bool, frame: CGRect,
            scale: CGFloat
        ) {
            self.preview = preview
            self.request = request
            self.isSource = isSource
            shadow = WorkspaceSwipeShadow.makeLayer(around: frame, scale: scale)
            layer.frame = frame
            layer.contentsScale = scale
            layer.preferredDynamicRange = .standard
            layer.isOpaque = false
            layer.contentsGravity = .resize
            if let preview {
                layer.contents = preview.surface
                layer.contentsRect = preview.layerContentsRect
            } else {
                layer.cornerRadius = WorkspaceSwipeShadow.cornerRadius
                layer.backgroundColor = CGColor(gray: 0.12, alpha: 0.42)
            }
        }

        func update(
            _ preview: OverviewPreviewFrame, presentation: PreviewCaptureCoordinator.Presentation, fades: Bool = false
        ) {
            let retirement = self.preview.map { RetiredFrames($0, presentation: presentation) }
            self.preview = preview
            CATransaction.setCompletionBlock { withExtendedLifetime(retirement) {} }
            layer.cornerRadius = 0
            layer.backgroundColor = nil
            layer.contents = preview.surface
            layer.contentsRect = preview.layerContentsRect
            if fades {
                let fade = CATransition()
                fade.duration = Self.refreshFadeDuration
                layer.add(fade, forKey: Self.refreshFadeKey)
            }
        }
    }

    private enum RetiredFrameStorage {
        case one(OverviewPreviewFrame)
        case many([OverviewPreviewFrame])
    }

    @MainActor
    final class RetiredFrames {
        private let frames: RetiredFrameStorage
        private let presentation: PreviewCaptureCoordinator.Presentation

        init(_ frame: OverviewPreviewFrame, presentation: PreviewCaptureCoordinator.Presentation) {
            frames = .one(frame)
            self.presentation = presentation
        }

        init(_ frames: [OverviewPreviewFrame], presentation: PreviewCaptureCoordinator.Presentation) {
            self.frames = .many(frames)
            self.presentation = presentation
        }

        isolated deinit {
            switch frames {
            case let .one(frame): presentation.release(frame)
            case let .many(frames):
                for frame in frames { presentation.release(frame) }
            }
        }
    }

    static func translation(_ offset: CGVector, scale: CGFloat) -> CGAffineTransform {
        CGAffineTransform(
            translationX: (offset.dx * scale).rounded() / scale,
            y: (offset.dy * scale).rounded() / scale
        )
    }

    static func forEachBackToFrontIndex(in items: [Item], ranks: [UInt32: Int], draw: (Int) -> Void) {
        let fallback = items.indices.sorted { lhs, rhs in
            let left = items[lhs]
            let right = items[rhs]
            if left.floating != right.floating { return right.floating }
            return (left.focusRank ?? .max) > (right.focusRank ?? .max)
        }
        guard items.count > 1, !ranks.isEmpty else {
            fallback.forEach(draw)
            return
        }
        func rank(at index: Int) -> Int? {
            guard let id = UInt32(exactly: items[index].token.windowId) else { return nil }
            return ranks[id]
        }
        withTemporaryAllocation(of: (index: Int, rank: Int).self, capacity: items.count) { ranked in
            for index in fallback {
                if let rank = rank(at: index) { ranked.append((index, rank)) }
            }
            var elements = ranked.mutableSpan
            elements.withUnsafeMutableBufferPointer { buffer in
                var order = buffer
                order.sort { $0.rank > $1.rank }
            }
            var next = 0
            for index in fallback {
                if rank(at: index) == nil {
                    draw(index)
                } else {
                    draw(ranked[next].index)
                    next += 1
                }
            }
        }
    }

    struct LayerLayout {
        let frame: CGRect
        let scale: CGFloat
        let ranks: [UInt32: Int]
    }

    func makeWorkspaceLayer(
        items: [Item], source: Bool, layout: borrowing LayerLayout, frames: [WindowHandle: OverviewPreviewFrame]
    ) -> CALayer {
        let frame = layout.frame
        let scale = layout.scale
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: frame.size)
        layer.masksToBounds = true
        Self.forEachBackToFrontIndex(in: items, ranks: layout.ranks) { index in
            let item = items[index]
            let content = Content(
                preview: frames[item.handle], request: item.captureRequest(backingScale: scale), isSource: source,
                frame: item.frame.offsetBy(dx: -frame.minX, dy: -frame.minY), scale: scale
            )
            contents[item.handle, default: []].append(content)
            if !source { destinationRanks[item.token] = items.count - destinationRanks.count }
            layer.addSublayer(content.shadow)
            layer.addSublayer(content.layer)
        }
        return layer
    }

    func makeSourceSnapshotLayers(_ snapshot: SourceSnapshot, items: [Item]) -> [CALayer] {
        let area = snapshot.key.frame
        let managed = items.map(\.frame)
        let frames = managed + snapshot.windowFrames.filter { frame in
            !managed.contains { $0.approximatelyEqual(to: frame, tolerance: FrameTolerance.frameWrite) }
        }
        let picture = makeSourceSnapshotLayer(snapshot)
        return frames.map {
            WorkspaceSwipeShadow.makeLayer(
                around: $0.offsetBy(dx: -area.minX, dy: -area.minY), scale: snapshot.key.scale
            )
        } + [picture]
    }

    private func makeSourceSnapshotLayer(_ snapshot: SourceSnapshot) -> CALayer {
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: snapshot.key.frame.size)
        layer.contentsScale = snapshot.key.scale
        layer.preferredDynamicRange = .standard
        layer.contentsGravity = .resize
        layer.contents = snapshot.image
        return layer
    }

    func invalidateBackdrop() {
        backdrop.clear()
    }

    func makeWallpaperLayer(_ image: CGImage, monitorFrame: CGRect, frame: CGRect) -> CALayer {
        let layer = CALayer()
        layer.frame = monitorFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        layer.contentsGravity = .resizeAspectFill
        layer.contents = image
        return layer
    }
}

@MainActor
final class WorkspaceSwipePreviewPanel: NSPanel {
    private var waitingForSourceFrames: Set<ObjectIdentifier>
    private var waitingForDestinationFrames: Set<ObjectIdentifier>

    var awaitsDestination: Bool {
        !waitingForDestinationFrames.isEmpty
    }

    private var isWaiting: Bool {
        !waitingForSourceFrames.isEmpty || awaitsDestination
    }

    func showIfReady() {
        if !isWaiting { reveal() }
    }

    private func reveal() {
        displayIfNeeded()
        orderFrontRegardless()
    }

    func showAfterRefreshing(_ handle: WindowHandle, isSource: Bool) -> Bool {
        guard isWaiting else { return false }
        let id = ObjectIdentifier(handle)
        let refreshed = isSource ? waitingForSourceFrames.remove(id) : waitingForDestinationFrames.remove(id)
        guard refreshed != nil, !isWaiting else { return false }
        reveal()
        return true
    }

    func showWithSourceSnapshot() {
        guard !waitingForSourceFrames.isEmpty else { return }
        waitingForSourceFrames.removeAll()
        showIfReady()
    }

    func showWithoutRefreshingDestination() -> Bool {
        waitingForDestinationFrames.removeAll()
        guard !isWaiting else { return false }
        reveal()
        return true
    }

    func cancelPendingReveal() {
        waitingForSourceFrames.removeAll()
        waitingForDestinationFrames.removeAll()
    }

    init(
        frame: CGRect, waitingFor source: [WorkspaceSwipePreview.Item],
        destination: [WorkspaceSwipePreview.Item] = []
    ) {
        waitingForSourceFrames = Set(source.map { ObjectIdentifier($0.handle) })
        waitingForDestinationFrames = Set(destination.map { ObjectIdentifier($0.handle) })
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        colorSpace = .sRGB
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
