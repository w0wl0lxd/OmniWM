// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import IOSurface
import QuartzCore

extension WorkspaceSwipePreview {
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

    @MainActor
    final class Content {
        static let refreshFadeKey = kCATransition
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
            let retirement = self.preview.map { RetiredFrame($0, presentation: presentation) }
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

    @MainActor
    private final class RetiredFrame {
        private let frame: OverviewPreviewFrame
        private let presentation: PreviewCaptureCoordinator.Presentation

        init(_ frame: OverviewPreviewFrame, presentation: PreviewCaptureCoordinator.Presentation) {
            self.frame = frame
            self.presentation = presentation
        }

        isolated deinit {
            presentation.release(frame)
        }
    }

    static func translation(_ offset: CGVector, scale: CGFloat) -> CGAffineTransform {
        guard offset.dx.isFinite, offset.dy.isFinite, scale.isFinite, scale > 0 else { return .identity }
        return CGAffineTransform(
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
        let picture = makeSourceSnapshotLayer(snapshot)
        return items.map {
            WorkspaceSwipeShadow.makeLayer(
                around: $0.frame.offsetBy(dx: -area.minX, dy: -area.minY), scale: snapshot.key.scale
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
    struct Previous: Sendable {
        let snapshot: WorkspaceSwipePreview.SourceSnapshot?
        let presentation: PreviewCaptureCoordinator.Presentation?
    }

    struct Replacement {
        let previous: Previous
        let source: CALayer
        let destination: CALayer
        var remaining: Int
    }

    private(set) var replacement: Replacement?
    private(set) var sourceLayer: CALayer?
    private(set) var destinationLayer: CALayer?
    let root = CALayer()
    var glassLayer: CALayer?
    var waitingForRefresh: Set<ObjectIdentifier> = []

    func install(
        _ source: CALayer, _ destination: CALayer, returning: Previous? = nil, count: Int = 0,
        trailing: CALayer? = nil
    ) {
        if let returning {
            replacement = Replacement(previous: returning, source: source, destination: destination, remaining: count)
            swap(&sourceLayer, &destinationLayer)
            sourceLayer?.isHidden = false
            return
        }
        guard let wallpaper = root.sublayers?.first else { return }
        root.sublayers = [wallpaper, glassLayer, trailing, source, destination].compactMap { $0 }
        sourceLayer = source
        destinationLayer = destination
    }

    @discardableResult
    func receivedReturnFrame() -> Bool {
        guard replacement != nil else { return false }
        replacement?.remaining -= 1
        guard replacement?.remaining == 0, let replacement, let sourceLayer, let destinationLayer else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.replacement = nil
        CATransaction.setCompletionBlock { [previous = replacement.previous] in withExtendedLifetime(previous) {} }
        replacement.source.setAffineTransform(sourceLayer.affineTransform())
        replacement.destination.setAffineTransform(destinationLayer.affineTransform())
        for (old, new) in [(sourceLayer, replacement.source), (destinationLayer, replacement.destination)] {
            for key in old.animationKeys() ?? [] {
                if let animation = old.animation(forKey: key) { new.add(animation, forKey: key) }
            }
        }
        replacement.destination.isHidden = false
        install(replacement.source, replacement.destination)
        CATransaction.commit()
        return true
    }

    private var sourceRemaining: Int
    private var destinationRemaining: Int

    func showIfReady() {
        guard sourceRemaining == 0, destinationRemaining == 0, waitingForRefresh.isEmpty else { return }
        displayIfNeeded()
        orderFrontRegardless()
    }

    func receivedFrame(source: Bool) {
        if source {
            guard sourceRemaining > 0 else { return }
            sourceRemaining -= 1
        } else {
            guard destinationRemaining > 0 else { return }
            destinationRemaining -= 1
        }
        showIfReady()
    }

    func showWithSourceSnapshot() {
        guard sourceRemaining > 0 else { return }
        sourceRemaining = 0
        showIfReady()
    }

    func stopWaitingForDestination() {
        guard destinationRemaining > 0 else { return }
        destinationRemaining = 0
        showIfReady()
    }

    func cancelPendingReveal() {
        sourceRemaining = 0
        destinationRemaining = 0
        waitingForRefresh.removeAll()
    }

    func teardown() {
        cancelPendingReveal()
        replacement = nil
        sourceLayer = nil
        destinationLayer = nil
        glassLayer?.mask = nil
        glassLayer = nil
        root.sublayers = nil
    }

    init(frame: CGRect, waitingForSource: Int, waitingForDestination: Int) {
        sourceRemaining = waitingForSource
        destinationRemaining = waitingForDestination
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        colorSpace = .sRGB
        root.frame = CGRect(origin: .zero, size: frame.size)
        root.masksToBounds = true
        let view = NSView(frame: root.frame)
        view.wantsLayer = true
        view.layer = root
        contentView = view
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
