// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import IOSurface
import QuartzCore

@MainActor
private final class OverviewDragGhostContentView: NSView {
    var onBackingScaleChanged: ((CGFloat) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
    }

    private func updateBackingScale() {
        onBackingScaleChanged?(window?.backingScaleFactor ?? 1)
    }
}

@MainActor
final class OverviewDragGhost: NSPanel {
    let thumbnail = CALayer()
    private let root = CALayer()
    private let feedback = CATextLayer()
    private let thumbnailFrame: CGRect
    private let ownedWindowRegistry: OwnedWindowRegistry
    private var surfaceId: String?
    private var feedbackText: String?
    private var feedbackIsValid: Bool?
    private(set) var preview: OverviewPreviewFrame?

    init(originalFrame: CGRect, ownedWindowRegistry: OwnedWindowRegistry) {
        self.ownedWindowRegistry = ownedWindowRegistry
        let safeWidth = originalFrame.width.isFinite && originalFrame.width > 0 ? originalFrame.width : 480
        let safeHeight = originalFrame.height.isFinite && originalFrame.height > 0 ? originalFrame.height : 320
        let size = CGSize(width: max(240, safeWidth * 0.5), height: safeHeight * 0.5 + 32)
        thumbnailFrame = CGRect(x: 0, y: 32, width: size.width, height: size.height - 32)
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        ignoresMouseEvents = true
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        alphaValue = 1
        configureLayers(size: size)

        let surfaceId = "overview-drag-ghost-\(ObjectIdentifier(self).hashValue)"
        self.surfaceId = surfaceId
        ownedWindowRegistry.register(
            self,
            surfaceId: surfaceId,
            policy: SurfacePolicy(
                kind: .dragGhost,
                hitTestPolicy: .passthrough,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )
    }

    private func configureLayers(size: CGSize) {
        let view = OverviewDragGhostContentView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer = root
        view.onBackingScaleChanged = { [weak self] scale in
            self?.updateContentsScale(scale)
        }
        contentView = view
        root.frame = view.bounds
        root.backgroundColor = OverviewRenderStyle.Colors.windowBackground
        root.cornerRadius = OverviewRenderStyle.Metrics.windowCornerRadius
        root.masksToBounds = true
        thumbnail.contentsGravity = .resize
        thumbnail.frame = thumbnailFrame
        thumbnail.opacity = 0.5
        root.addSublayer(thumbnail)
        feedback.frame = CGRect(x: 10, y: 7, width: size.width - 20, height: 19)
        feedback.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        feedback.fontSize = 13
        feedback.alignmentMode = .center
        feedback.truncationMode = .end
        root.addSublayer(feedback)
        updateContentsScale(backingScaleFactor)
    }

    private func updateContentsScale(_ scale: CGFloat) {
        let resolvedScale = scale.isFinite && scale > 0 ? scale : 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.contentsScale = resolvedScale
        feedback.contentsScale = resolvedScale
        CATransaction.commit()
    }

    isolated deinit {
        destroy()
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    func updatePreview(_ frame: OverviewPreviewFrame?) {
        guard surfaceId != nil, preview !== frame else { return }
        let previous = preview
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime(previous) {} }
        preview = frame
        thumbnail.contents = frame?.surface
        thumbnail.contentsRect = frame?.contentsRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let contentSize = frame.map {
            CGSize(
                width: CGFloat($0.surface.width) * $0.contentsRect.width,
                height: CGFloat($0.surface.height) * $0.contentsRect.height
            )
        } ?? .zero
        thumbnail.frame = OverviewRenderGeometry.aspectFitRect(contentSize: contentSize, in: thumbnailFrame)
        CATransaction.commit()
    }

    func updateFeedback(_ text: String, isValid: Bool) {
        guard feedbackText != text || feedbackIsValid != isValid else { return }
        feedbackText = text
        feedbackIsValid = isValid
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        feedback.string = text
        feedback.foregroundColor = isValid
            ? OverviewRenderStyle.Colors.textWhite
            : NSColor.systemRed.cgColor
        CATransaction.commit()
    }

    func moveTo(cursorLocation: CGPoint) {
        guard surfaceId != nil, cursorLocation.x.isFinite, cursorLocation.y.isFinite else { return }
        var target = CGRect(origin: CGPoint(
            x: cursorLocation.x + 10,
            y: cursorLocation.y - frame.height - 10
        ), size: frame.size)
        if let screen = NSScreen.screen(containing: cursorLocation) {
            target = FloatingFrameGeometry.clamped(target, in: screen.frame)
        }
        setFrameOrigin(target.origin)
    }

    func showAt(cursorLocation: CGPoint) {
        guard surfaceId != nil else { return }
        moveTo(cursorLocation: cursorLocation)
        orderFrontRegardless()
    }

    func destroy() {
        guard let surfaceId else { return }
        updatePreview(nil)
        self.surfaceId = nil
        ownedWindowRegistry.unregister(surfaceId: surfaceId)
        orderOut(nil)
        close()
    }
}
