// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class ParkingEdgeMaskManager {
    private var windowsByKey: [ParkingEdgeMaskKey: ParkingEdgeMaskWindow] = [:]
    private let pointerLocation: @MainActor () -> CGPoint
    private let sleep: @MainActor (Duration) async throws -> Void
    var canInteract: @MainActor (Bool) -> Bool = { _ in true }
    var animationsEnabled: @MainActor () -> Bool = { true }
    var navigationInterval: @MainActor () -> TimeInterval = { SettingsExport.Focus.defaults().edgeNavigationInterval }
    var onActivate: (@MainActor (ParkingEdgeMaskKey, ParkingEdgeNavigation) -> Bool)?

    init(
        pointerLocation: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.pointerLocation = pointerLocation
        self.sleep = sleep
    }

    isolated deinit {
        for window in windowsByKey.values {
            window.destroy()
        }
    }

    func apply(_ masks: [DesiredParkingEdgeMask]) {
        var staleKeys = Set(windowsByKey.keys)

        for mask in masks {
            staleKeys.remove(mask.key)
            let window = windowsByKey[mask.key] ?? {
                let window = ParkingEdgeMaskWindow(
                    key: mask.key,
                    pointerLocation: pointerLocation,
                    sleep: sleep,
                    canInteract: { [weak self] in self?.canInteract($0) == true },
                    animationsEnabled: { [weak self] in self?.animationsEnabled() == true },
                    navigationInterval: { [weak self] in
                        self?.navigationInterval() ?? SettingsExport.Focus.defaults().edgeNavigationInterval
                    },
                    onActivate: { [weak self] in self?.onActivate?(mask.key, $0) == true }
                )
                windowsByKey[mask.key] = window
                return window
            }()
            window.apply(mask)
        }

        for key in staleKeys {
            windowsByKey.removeValue(forKey: key)?.destroy()
        }
    }

    func removeAll() {
        for window in windowsByKey.values {
            window.destroy()
        }
        windowsByKey.removeAll()
    }
}

@MainActor
final class ParkingEdgeMaskWindow: NSPanel {
    static let windowLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
    static let opaqueMaskColor: NSColor = .black
    static let keepAliveCapColor = NSColor(calibratedWhite: 0, alpha: 0.996)

    private enum HoverPhase {
        case outside
        case entered
        case awaitingTarget
        case consumed
    }

    private let key: ParkingEdgeMaskKey
    private let surfaceId: String
    private let pointerLocation: @MainActor () -> CGPoint
    private let sleep: @MainActor (Duration) async throws -> Void
    private let canInteract: @MainActor (Bool) -> Bool
    private let animationsEnabled: @MainActor () -> Bool
    private let navigationInterval: @MainActor () -> TimeInterval
    private let onActivate: @MainActor (ParkingEdgeNavigation) -> Bool
    private var appliedMask: DesiredParkingEdgeMask?
    private var phase = HoverPhase.outside
    private(set) var dwellTask: Task<Void, Never>?
    private var fin: ParkingEdgeFinWindow?
    private var keepAliveCaps: [ParkingEdgeKeepAliveCapWindow] = []

    init(
        key: ParkingEdgeMaskKey,
        pointerLocation: @escaping @MainActor () -> CGPoint,
        sleep: @escaping @MainActor (Duration) async throws -> Void,
        canInteract: @escaping @MainActor (Bool) -> Bool,
        animationsEnabled: @escaping @MainActor () -> Bool,
        navigationInterval: @escaping @MainActor () -> TimeInterval = {
            SettingsExport.Focus.defaults().edgeNavigationInterval
        },
        onActivate: @escaping @MainActor (ParkingEdgeNavigation) -> Bool
    ) {
        self.key = key
        self.pointerLocation = pointerLocation
        self.sleep = sleep
        self.canInteract = canInteract
        self.animationsEnabled = animationsEnabled
        self.navigationInterval = navigationInterval
        self.onActivate = onActivate
        surfaceId = "parking-edge-mask-\(key.monitorId.displayId)-\(key.side.rawValue)"

        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        isOpaque = true
        backgroundColor = Self.opaqueMaskColor
        level = Self.windowLevel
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

        let maskView = ParkingEdgeMaskView(frame: .zero)
        maskView.onHoverChange = { [weak self] in self?.updateHover() }
        maskView.onActivate = { [weak self] in self?.activate(isHover: false) }
        maskView.wantsLayer = true
        maskView.layer?.backgroundColor = Self.opaqueMaskColor.cgColor
        contentView = maskView

        let maskWindowNumber = windowNumber
        if maskWindowNumber > 0 {
            SkyLight.shared.excludeFromScreencaptureWindowSelection(UInt32(maskWindowNumber))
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

    private var interactionFrame: CGRect {
        if let maskFrame = appliedMask?.frame,
           !maskFrame.isNull, !maskFrame.isInfinite,
           maskFrame.origin.x.isFinite, maskFrame.origin.y.isFinite,
           maskFrame.size.hasFinitePositiveDimensions()
        {
            return maskFrame
        }
        return frame
    }

    func apply(_ mask: DesiredParkingEdgeMask) {
        let previous = appliedMask
        appliedMask = mask
        if previous?.drawsMask != mask.drawsMask {
            let isOpaqueMask = mask.drawsMask
            let color: NSColor = isOpaqueMask ? Self.opaqueMaskColor : .clear
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            isOpaque = isOpaqueMask
            backgroundColor = color
            contentView?.layer?.backgroundColor = color.cgColor
            CATransaction.commit()
        }
        guard !mask.frame.isNull, !mask.frame.isInfinite,
              mask.frame.origin.x.isFinite, mask.frame.origin.y.isFinite,
              mask.frame.size.hasFinitePositiveDimensions()
        else {
            endHover()
            if !keepAliveCaps.isEmpty {
                syncKeepAliveCaps([])
            }
            if isVisible {
                orderOut(nil)
            }
            return
        }
        if mask.hasKeepAliveCaps || !keepAliveCaps.isEmpty {
            syncKeepAliveCaps(mask.effectiveKeepAliveCapFrames)
        }
        let bodyFrame = mask.opaqueBodyFrame
        guard bodyFrame.size.hasFinitePositiveDimensions() else {
            if isVisible {
                orderOut(nil)
            }
            if mask.navigation == nil {
                cancelDwell()
                fin?.hide()
            } else {
                updateDwell()
            }
            return
        }
        applyMaskFrameAndNavigation(mask, bodyFrame: bodyFrame, previous: previous)
        if !isVisible {
            orderFrontRegardless()
        }
    }

    private func syncKeepAliveCaps(_ capFrames: [CGRect]) {
        while keepAliveCaps.count > capFrames.count {
            keepAliveCaps.removeLast().destroy()
        }
        for (index, capFrame) in capFrames.enumerated() {
            let cap: ParkingEdgeKeepAliveCapWindow
            if index < keepAliveCaps.count {
                cap = keepAliveCaps[index]
            } else {
                cap = ParkingEdgeKeepAliveCapWindow(
                    key: key,
                    slotIndex: index,
                    onHoverChange: { [weak self] in self?.updateHover() },
                    onActivate: { [weak self] in self?.activate(isHover: false) }
                )
                keepAliveCaps.append(cap)
            }
            cap.show(frame: capFrame)
        }
    }

    private func applyMaskFrameAndNavigation(
        _ mask: DesiredParkingEdgeMask,
        bodyFrame: CGRect,
        previous: DesiredParkingEdgeMask?
    ) {
        if previous?.opaqueBodyFrame != bodyFrame || frame != bodyFrame {
            if previous?.frame != mask.frame {
                endHover()
            }
            setFrame(bodyFrame, display: true)
            contentView?.frame = CGRect(origin: .zero, size: bodyFrame.size)
        } else if previous?.navigation != mask.navigation {
            let continuesNavigation = phase == .awaitingTarget
                && previous?.navigation?.workspaceId == mask.navigation?.workspaceId
                && previous?.navigation?.target != mask.navigation?.target
            cancelDwell()
            if continuesNavigation {
                phase = .entered
            } else if phase != .outside {
                phase = .consumed
            }
        }
        if mask.navigation == nil {
            cancelDwell()
            fin?.hide()
        } else {
            updateDwell()
        }
    }

    func updateHover() {
        let point = pointerLocation()
        let fullFrame = interactionFrame
        guard NSMouseInRect(point, fullFrame, false) || fin?.contains(point) == true else {
            endHover()
            return
        }
        guard phase == .outside else { return }
        phase = .entered
        guard appliedMask?.navigation != nil, canInteract(false) else { return }
        let fin = fin ?? {
            let window = ParkingEdgeFinWindow(
                key: key,
                onHoverChange: { [weak self] in self?.updateHover() },
                onActivate: { [weak self] in self?.activate(isHover: false) }
            )
            self.fin = window
            return window
        }()
        fin.show(at: point, maskFrame: fullFrame, animated: animationsEnabled())
        updateDwell()
    }

    private func updateDwell() {
        guard phase == .entered else { return }
        guard appliedMask?.navigation?.hoverEnabled == true,
              fin?.isVisible == true,
              NSMouseInRect(pointerLocation(), interactionFrame, false) || fin?.contains(pointerLocation()) == true,
              canInteract(true)
        else {
            cancelDwell()
            return
        }
        guard dwellTask == nil else { return }
        let rawInterval = navigationInterval()
        let interval = rawInterval.isFinite
            ? min(max(0, rawInterval), 3_600)
            : SettingsExport.Focus.defaults().edgeNavigationInterval
        fin?.setProgress(duration: interval)
        let sleep = sleep
        dwellTask = Task { @MainActor [weak self] in
            do {
                try await sleep(.seconds(interval))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.activate(isHover: true)
        }
    }

    private func activate(isHover: Bool) {
        guard let navigation = appliedMask?.navigation,
              NSMouseInRect(pointerLocation(), interactionFrame, false) || fin?.contains(pointerLocation()) == true,
              canInteract(isHover),
              !isHover || phase == .entered && navigation.hoverEnabled
        else {
            endHover()
            return
        }
        phase = .awaitingTarget
        cancelDwell()
        fin?.setProgress(duration: 0)
        if !onActivate(navigation) {
            phase = .consumed
            cancelDwell()
        }
    }

    private func cancelDwell() {
        dwellTask?.cancel()
        dwellTask = nil
        fin?.setProgress(duration: nil)
    }

    private func endHover() {
        phase = .outside
        cancelDwell()
        fin?.hide()
    }

    func destroy() {
        appliedMask = nil
        endHover()
        for cap in keepAliveCaps {
            cap.destroy()
        }
        keepAliveCaps.removeAll()
        fin?.destroy()
        fin = nil
        SurfaceCoordinator.shared.unregister(window: self)
        orderOut(nil)
        close()
    }
}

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

private final class ParkingEdgeMaskView: NSView {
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
