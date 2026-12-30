// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import GhosttyKit
import QuartzCore

@MainActor
struct GhosttySurfaceDisplayTestHooks {
    var displayId: (NSWindow) -> UInt32?
    var readSize: () -> ghostty_surface_size_s
    var setDisplayId: (UInt32) -> Void
    var setContentScale: (CGFloat) -> Void
    var setSize: (GhosttySurfacePixelSize) -> Void
}

extension GhosttySurfaceView {
    private var displayId: UInt32? {
        if let displayHooksForTests, let window {
            return displayHooksForTests.displayId(window)
        }
        guard let screen = window?.screen ?? NSScreen.main else { return nil }
        return screen.displayId
    }

    func updateDisplayState() {
        guard ghosttySurface != nil || displayHooksForTests != nil, let window else { return }
        let scale = window.backingScaleFactor
        guard scale.isFinite, scale > 0 else { return }

        if let layer, layer.contentsScale != scale {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contentsScale = scale
            CATransaction.commit()
        }

        if let displayId, displayId != lastAppliedDisplayId {
            if let surface = ghosttySurface {
                ghostty_surface_set_display_id(surface, displayId)
            } else {
                displayHooksForTests?.setDisplayId(displayId)
            }
            lastAppliedDisplayId = displayId
            lastAppliedSurfacePixelSize = nil
        }

        if lastAppliedContentScale != scale {
            if let surface = ghosttySurface {
                ghostty_surface_set_content_scale(surface, scale, scale)
            } else {
                displayHooksForTests?.setContentScale(scale)
            }
            lastAppliedContentScale = scale
            lastAppliedSurfacePixelSize = nil
        }

        syncGhosttySurfaceSize(backingScale: scale)
    }

    func refreshDisplayStateForCurrentScreen() {
        lastAppliedDisplayId = nil
        lastAppliedContentScale = nil
        lastAppliedSurfacePixelSize = nil
        updateDisplayState()
    }

    func syncGhosttySurfaceSize(backingScale explicitBackingScale: CGFloat? = nil) {
        guard let scale = explicitBackingScale ?? window?.backingScaleFactor else { return }
        let surfaceSize: ghostty_surface_size_s
        if let surface = ghosttySurface {
            surfaceSize = ghostty_surface_size(surface)
        } else if let displayHooksForTests {
            surfaceSize = displayHooksForTests.readSize()
        } else {
            return
        }

        let pixelSize = GhosttySurfacePixelSizeNormalizer.normalize(
            pointSize: frame.size,
            backingScale: scale,
            cellMetrics: GhosttySurfaceCellMetrics(surfaceSize: surfaceSize)
        )
        guard let pixelSize, pixelSize != lastAppliedSurfacePixelSize else { return }

        if let surface = ghosttySurface {
            ghostty_surface_set_size(surface, pixelSize.widthPx, pixelSize.heightPx)
        } else {
            displayHooksForTests?.setSize(pixelSize)
        }
        lastAppliedSurfacePixelSize = pixelSize
    }
}
