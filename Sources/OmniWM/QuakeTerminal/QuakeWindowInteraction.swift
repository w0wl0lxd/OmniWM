// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class QuakeWindowInteraction {
    private let resizeEdgeThreshold: CGFloat = 8.0

    private enum InteractionMode {
        case terminal
        case windowMove(startOrigin: CGPoint, startMouseLocation: CGPoint)
        case windowResize(edges: ResizeEdge, startFrame: NSRect, startMouseLocation: CGPoint)
    }

    private var interactionMode: InteractionMode = .terminal
    private(set) var isInteracting: Bool = false

    func handleMouseDown(_ event: NSEvent, in view: NSView) -> Bool {
        guard let window = view.window else { return false }

        let point = view.convert(event.locationInWindow, from: nil)
        let edges = detectResizeEdges(at: point, in: view)

        if !edges.isEmpty {
            isInteracting = true
            interactionMode = .windowResize(
                edges: edges,
                startFrame: window.frame,
                startMouseLocation: NSEvent.mouseLocation
            )
            return true
        }

        if event.modifierFlags.isSuperset(of: [.command, .option]) {
            isInteracting = true
            interactionMode = .windowMove(startOrigin: window.frame.origin, startMouseLocation: NSEvent.mouseLocation)
            NSCursor.closedHand.set()
            return true
        }

        return false
    }

    func handleMouseUp(in view: NSView, onFrameChanged: ((NSRect) -> Void)?) -> Bool {
        switch interactionMode {
        case .terminal:
            return false
        case let .windowMove(startOrigin, _):
            if let frame = view.window?.frame,
               let changedFrame = QuakeTerminalGeometryPolicy.changedFrame(
                   from: CGRect(origin: startOrigin, size: frame.size),
                   to: frame
               )
            {
                onFrameChanged?(changedFrame)
            }
            NSCursor.arrow.set()
        case let .windowResize(_, startFrame, _):
            if let frame = view.window?.frame,
               let changedFrame = QuakeTerminalGeometryPolicy.changedFrame(from: startFrame, to: frame)
            {
                onFrameChanged?(changedFrame)
            }
            NSCursor.arrow.set()
        }
        return true
    }

    func finishMouseUp() {
        isInteracting = false
        interactionMode = .terminal
    }

    func cancelInteraction() {
        guard isInteracting else { return }
        isInteracting = false
        interactionMode = .terminal
        NSCursor.arrow.set()
    }

    func updateCursor(for event: NSEvent, in view: NSView) {
        let point = view.convert(event.locationInWindow, from: nil)
        let edges = detectResizeEdges(at: point, in: view)

        if !edges.isEmpty {
            edges.cursor.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    func handleMouseDrag(in view: NSView) -> Bool {
        handleMouseDrag(in: view, currentMouseLocation: NSEvent.mouseLocation)
    }

    func handleMouseDrag(in view: NSView, currentMouseLocation current: CGPoint) -> Bool {
        guard let window = view.window else { return false }
        switch interactionMode {
        case .terminal:
            return false
        case let .windowMove(startOrigin, startMouseLocation):
            let delta = CGPoint(x: current.x - startMouseLocation.x, y: current.y - startMouseLocation.y)
            let proposedFrame = NSRect(
                origin: CGPoint(x: startOrigin.x + delta.x, y: startOrigin.y + delta.y),
                size: window.frame.size
            )
            let targetFrame = constrainedInteractiveFrame(proposedFrame, for: window, pointerLocation: current)
            applyInteractiveFrame(targetFrame, to: window)
        case let .windowResize(edges, startFrame, startMouseLocation):
            let delta = CGPoint(x: current.x - startMouseLocation.x, y: current.y - startMouseLocation.y)
            let activeSafeFrame = safeFrame(for: window, pointerLocation: nil)
            let proposedFrame = calculateResizedFrame(
                startFrame: startFrame,
                edges: edges,
                delta: delta,
                safeFrame: activeSafeFrame
            )
            let targetFrame = activeSafeFrame.map {
                QuakeTerminalGeometryPolicy.clampedInteractiveFrame(proposedFrame, in: $0)
            } ?? proposedFrame
            applyInteractiveFrame(targetFrame, to: window)
        }
        return true
    }

    private func applyInteractiveFrame(_ frame: NSRect, to window: NSWindow) {
        let apply = {
            if frame.size == window.frame.size {
                window.setFrameOrigin(frame.origin)
            } else {
                window.setFrame(frame, display: true)
            }
        }
        if let quakeWindow = window as? QuakeTerminalWindow {
            quakeWindow.withUnconstrainedFrame(apply)
        } else {
            apply()
        }
    }

    private func constrainedInteractiveFrame(
        _ proposedFrame: NSRect,
        for window: NSWindow,
        pointerLocation: CGPoint?
    ) -> NSRect {
        guard let activeSafeFrame = safeFrame(for: window, pointerLocation: pointerLocation) else {
            return proposedFrame
        }
        return QuakeTerminalGeometryPolicy.clampedInteractiveFrame(proposedFrame, in: activeSafeFrame)
    }

    private func safeFrame(
        for window: NSWindow,
        pointerLocation: CGPoint?
    ) -> NSRect? {
        let screen: NSScreen? = if let pointerLocation,
                                   let pointerScreen = NSScreen.screens.first(where: {
                                       $0.frame.contains(pointerLocation)
                                   })
        {
            pointerScreen
        } else {
            window.screen
        }
        guard let screen else { return nil }
        return (window as? QuakeTerminalWindow)?.safeFrameProvider?(screen)
            ?? QuakeTerminalPlacement.safePlacementFrame(on: screen)
    }

    private func detectResizeEdges(at point: CGPoint, in view: NSView) -> ResizeEdge {
        let paneFrame: CGRect
        let containerBounds: CGRect
        if let contentView = view.window?.contentView {
            paneFrame = contentView.convert(view.bounds, from: view)
            containerBounds = contentView.bounds
        } else {
            paneFrame = view.frame
            containerBounds = view.superview?.bounds ?? view.frame
        }
        return GhosttySurfaceResizeEdgeClassifier.classifyEdges(
            at: point,
            localBounds: view.bounds,
            paneFrame: paneFrame,
            containerBounds: containerBounds,
            threshold: resizeEdgeThreshold
        )
    }

    private func validatedSafeFrame(_ safeFrame: NSRect?) -> NSRect? {
        guard let safeFrame,
              safeFrame.width > 0,
              safeFrame.height > 0,
              safeFrame.minX.isFinite,
              safeFrame.minY.isFinite,
              safeFrame.width.isFinite,
              safeFrame.height.isFinite
        else {
            return nil
        }
        return safeFrame
    }

    func calculateResizedFrame(
        startFrame: NSRect,
        edges: ResizeEdge,
        delta: CGPoint,
        safeFrame: NSRect? = nil
    ) -> NSRect {
        var frame = startFrame
        let validSafeFrame = validatedSafeFrame(safeFrame)
        let minWidth = min(
            QuakeTerminalGeometryPolicy.minimumFrameWidthPoints,
            validSafeFrame?.width ?? QuakeTerminalGeometryPolicy.minimumFrameWidthPoints
        )
        let minHeight = min(
            QuakeTerminalGeometryPolicy.minimumFrameHeightPoints,
            validSafeFrame?.height ?? QuakeTerminalGeometryPolicy.minimumFrameHeightPoints
        )

        if edges.contains(.right) {
            var width = max(minWidth, startFrame.width + delta.x)
            if let validSafeFrame {
                width = min(width, max(minWidth, validSafeFrame.maxX - frame.origin.x))
            }
            frame.size.width = width
        }
        if edges.contains(.left) {
            let maxX = startFrame.maxX
            var newMinX = min(startFrame.origin.x + delta.x, maxX - minWidth)
            if let validSafeFrame {
                newMinX = max(newMinX, min(validSafeFrame.minX, maxX - minWidth))
            }
            frame.origin.x = newMinX
            frame.size.width = maxX - newMinX
        }
        if edges.contains(.top) {
            var height = max(minHeight, startFrame.height + delta.y)
            if let validSafeFrame {
                height = min(height, max(minHeight, validSafeFrame.maxY - frame.origin.y))
            }
            frame.size.height = height
        }
        if edges.contains(.bottom) {
            let maxY = startFrame.maxY
            var newMinY = min(startFrame.origin.y + delta.y, maxY - minHeight)
            if let validSafeFrame {
                newMinY = max(newMinY, min(validSafeFrame.minY, maxY - minHeight))
            }
            frame.origin.y = newMinY
            frame.size.height = maxY - newMinY
        }
        return frame
    }
}

struct GhosttySurfaceResizeEdgeClassifier {
    private static let perimeterTolerance: CGFloat = 0.5

    static func classifyEdges(
        at point: CGPoint,
        localBounds: CGRect,
        paneFrame: CGRect,
        containerBounds: CGRect,
        threshold: CGFloat
    ) -> ResizeEdge {
        var edges: ResizeEdge = []

        if point.x <= threshold,
           abs(paneFrame.minX - containerBounds.minX) <= perimeterTolerance
        {
            edges.insert(.left)
        } else if point.x >= localBounds.width - threshold,
                  abs(paneFrame.maxX - containerBounds.maxX) <= perimeterTolerance
        {
            edges.insert(.right)
        }

        if point.y <= threshold,
           abs(paneFrame.minY - containerBounds.minY) <= perimeterTolerance
        {
            edges.insert(.bottom)
        } else if point.y >= localBounds.height - threshold,
                  abs(paneFrame.maxY - containerBounds.maxY) <= perimeterTolerance
        {
            edges.insert(.top)
        }

        return edges
    }
}
