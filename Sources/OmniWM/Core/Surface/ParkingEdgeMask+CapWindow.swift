// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class ParkingEdgeKeepAliveCapWindow: NSPanel {
    private let surfaceId: String

    init(
        key: ParkingEdgeMaskKey,
        slotIndex: Int,
        onHoverChange: @escaping @MainActor () -> Void,
        onActivate: @escaping @MainActor () -> Void
    ) {
        surfaceId = "parking-edge-cap-\(key.monitorId.displayId)-\(key.side.rawValue)-\(slotIndex)"

        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        isOpaque = false
        backgroundColor = ParkingEdgeMaskWindow.keepAliveCapColor
        level = ParkingEdgeMaskWindow.windowLevel
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        let capView = ParkingEdgeMaskView(frame: .zero)
        capView.onHoverChange = onHoverChange
        capView.onActivate = onActivate
        capView.wantsLayer = true
        capView.layer?.backgroundColor = ParkingEdgeMaskWindow.keepAliveCapColor.cgColor
        contentView = capView

        let capWindowNumber = windowNumber
        if capWindowNumber > 0 {
            SkyLight.shared.excludeFromScreencaptureWindowSelection(UInt32(capWindowNumber))
        }

        SurfaceCoordinator.shared.register(
            window: self,
            id: surfaceId,
            policy: SurfacePolicy(
                kind: .parkingEdgeMask,
                hitTestPolicy: .interactive,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    isolated deinit {
        destroy()
    }

    func show(frame targetFrame: CGRect) {
        guard !targetFrame.isNull, !targetFrame.isInfinite,
              targetFrame.origin.x.isFinite, targetFrame.origin.y.isFinite,
              targetFrame.size.hasFinitePositiveDimensions()
        else {
            if isVisible {
                orderOut(nil)
            }
            return
        }
        if frame != targetFrame {
            setFrame(targetFrame, display: true)
            contentView?.frame = CGRect(origin: .zero, size: targetFrame.size)
        }
        if !isVisible {
            orderFrontRegardless()
        }
    }

    func destroy() {
        SurfaceCoordinator.shared.unregister(window: self)
        if isVisible {
            orderOut(nil)
        }
        close()
    }
}

@MainActor
final class ParkingEdgeMaskView: NSView {
    var onHoverChange: (@MainActor () -> Void)?
    var onActivate: (@MainActor () -> Void)?
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self, userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with _: NSEvent) {
        onHoverChange?()
    }

    override func mouseExited(with _: NSEvent) {
        onHoverChange?()
    }

    override func mouseMoved(with _: NSEvent) {
        onHoverChange?()
    }

    override func mouseDown(with _: NSEvent) {
        onActivate?()
    }
}
