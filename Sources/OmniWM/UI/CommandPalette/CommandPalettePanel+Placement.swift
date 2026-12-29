// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

extension CommandPalettePanel {
    func reveal(_ panel: NSPanel) {
        coverPointer(in: panel.frame)
        guard animatesPresentation else {
            panel.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = effectiveRevealDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func expand(_ panel: NSPanel) {
        let current = panel.frame
        guard let frame = Self.expandedFrame(
            for: current,
            displayedExpandedSize: displayedExpandedSize,
            visibleFrame: Self.targetVisibleFrame(for: panel)
        ) else {
            return
        }
        coverPointer(in: frame, excluding: current)
        transitionID += 1
        panel.contentMinSize = NSSize(
            width: min(Self.width, frame.width),
            height: min(Self.expandedHeight, frame.height)
        )
        guard animatesPresentation else {
            panel.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = effectiveExpansionDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private static func targetVisibleFrame(for panel: NSPanel) -> NSRect? {
        if let screen = panel.screen { return screen.visibleFrame }
        let frame = panel.frame
        guard isFiniteRect(frame) else { return nil }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screen(containing: center)?.visibleFrame
    }

    func rememberPlacement(_ panel: NSPanel, expanded: Bool) {
        let frame = panel.frame
        guard Self.isFiniteRect(frame), frame.width > 0, frame.height > 0 else { return }
        if expanded, frame.height >= Self.expandedHeight {
            if frame.size != displayedExpandedSize {
                savedExpandedSize = frame.size
            }
            displayedExpandedSize = frame.size
        }
        savedOrigin = NSPoint(
            x: frame.minX,
            y: frame.maxY - displayedExpandedSize.height
        )
    }

    func dismiss(_ panel: NSPanel, completion: @escaping @MainActor () -> Void) {
        transitionID += 1
        let currentTransition = transitionID
        dismissalCompletion = completion
        let currentFrame = panel.frame
        let collapsedHeight = min(Self.collapsedHeight, currentFrame.height)
        let frame = NSRect(
            x: currentFrame.minX,
            y: currentFrame.maxY - collapsedHeight,
            width: currentFrame.width,
            height: collapsedHeight
        )
        panel.contentMinSize = NSSize(
            width: min(Self.width, currentFrame.width),
            height: min(Self.collapsedHeight, collapsedHeight)
        )
        panel.ignoresMouseEvents = true
        guard Self.isFiniteRect(frame), frame.width > 0, frame.height > 0 else {
            completeDismissal(currentTransition)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = effectiveDismissalDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                self?.completeDismissal(currentTransition)
            }
        }
    }

    func cancelPendingDismissal() {
        transitionID += 1
        dismissalCompletion = nil
        panel?.ignoresMouseEvents = false
    }

    func completeDismissal(_ transition: Int) {
        guard transitionID == transition else { return }
        panel?.orderOut(nil)
        let completion = dismissalCompletion
        dismissalCompletion = nil
        completion?()
    }

    func scaledDuration(_ baseDuration: TimeInterval) -> TimeInterval {
        baseDuration / motionPolicy.animationSpeed
    }

    var effectiveRevealDuration: TimeInterval {
        scaledDuration(Self.revealDuration)
    }

    var effectiveExpansionDuration: TimeInterval {
        scaledDuration(Self.expansionDuration)
    }

    var effectiveDismissalDuration: TimeInterval {
        scaledDuration(Self.dismissalDuration)
    }

    static func placementFrame(
        visibleFrame: NSRect,
        screenFrame: NSRect,
        savedExpandedSize: NSSize,
        displayedExpandedSize: NSSize,
        savedOrigin: NSPoint?
    ) -> (collapsedFrame: NSRect, expandedSize: NSSize)? {
        guard isFiniteRect(visibleFrame),
              visibleFrame.width > 0,
              visibleFrame.height > 0,
              isFiniteRect(screenFrame)
        else {
            return nil
        }

        let baseWidth = savedExpandedSize.width.isFinite && savedExpandedSize.width > 0
            ? savedExpandedSize.width : Self.width
        let baseHeight = savedExpandedSize.height.isFinite && savedExpandedSize.height > 0
            ? savedExpandedSize.height : Self.expandedHeight
        let size = NSSize(
            width: min(baseWidth, visibleFrame.width),
            height: min(baseHeight, visibleFrame.height)
        )
        let collapsedHeight = min(Self.collapsedHeight, size.height)
        let priorWidth = displayedExpandedSize.width.isFinite && displayedExpandedSize.width > 0
            ? displayedExpandedSize.width : size.width
        let priorHeight = displayedExpandedSize.height.isFinite && displayedExpandedSize.height > 0
            ? displayedExpandedSize.height : size.height
        let savedTopCenter = savedOrigin.flatMap { origin -> NSPoint? in
            guard origin.x.isFinite, origin.y.isFinite else { return nil }
            return NSPoint(
                x: origin.x + priorWidth / 2,
                y: origin.y + priorHeight - collapsedHeight / 2
            )
        }
        let preferredOrigin = if let savedOrigin, let savedTopCenter, screenFrame.contains(savedTopCenter) {
            savedOrigin
        } else {
            NSPoint(x: visibleFrame.midX - size.width / 2, y: visibleFrame.midY - size.height / 2 + 80)
        }
        let x = min(max(preferredOrigin.x, visibleFrame.minX), visibleFrame.maxX - size.width)
        let y = min(max(preferredOrigin.y, visibleFrame.minY), visibleFrame.maxY - size.height)
        let collapsedFrame = NSRect(
            x: x,
            y: y + size.height - collapsedHeight,
            width: size.width,
            height: collapsedHeight
        )
        guard isFiniteRect(collapsedFrame) else { return nil }
        return (collapsedFrame, size)
    }

    static func expandedFrame(
        for panelFrame: NSRect,
        displayedExpandedSize: NSSize,
        visibleFrame: NSRect?
    ) -> NSRect? {
        guard isFiniteRect(panelFrame),
              panelFrame.width > 0,
              displayedExpandedSize.height.isFinite,
              displayedExpandedSize.height > 0
        else {
            return nil
        }
        var height = displayedExpandedSize.height
        var x = panelFrame.minX
        var y = panelFrame.maxY - height
        if let visibleFrame, isFiniteRect(visibleFrame), visibleFrame.width > 0, visibleFrame.height > 0 {
            height = min(height, visibleFrame.height)
            y = min(max(panelFrame.maxY - height, visibleFrame.minY), visibleFrame.maxY - height)
            x = min(max(x, visibleFrame.minX), visibleFrame.maxX - min(panelFrame.width, visibleFrame.width))
        }
        let width = if let visibleFrame, isFiniteRect(visibleFrame), visibleFrame.width > 0 {
            min(panelFrame.width, visibleFrame.width)
        } else {
            panelFrame.width
        }
        let frame = NSRect(x: x, y: y, width: width, height: height)
        return isFiniteRect(frame) ? frame : nil
    }

    static func isFiniteRect(_ rect: NSRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.width.isFinite && rect.size.height.isFinite
    }
}
