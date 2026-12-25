// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Cocoa

final class QuakeTerminalWindow: NSPanel {
    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        true
    }

    override var contentLayoutRect: NSRect {
        NSRect(origin: .zero, size: frame.size)
    }

    var isAnimating: Bool = false
    private(set) var allowsUnconstrainedFrame: Bool = false
    var safeFrameProvider: (@MainActor (NSScreen) -> CGRect)?

    convenience init() {
        self.init(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        setup()
    }

    private func setup() {
        identifier = NSUserInterfaceItemIdentifier(rawValue: "com.omniwm.quakeTerminal")
        setAccessibilitySubrole(.floatingWindow)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        tabbingMode = .disallowed
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
    }

    func withUnconstrainedFrame(_ body: () -> Void) {
        let previous = allowsUnconstrainedFrame
        allowsUnconstrainedFrame = true
        defer { allowsUnconstrainedFrame = previous }
        body()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard !isAnimating, !allowsUnconstrainedFrame, alphaValue > 0 else {
            return frameRect
        }
        guard let resolvedScreen = screen ?? self.screen else {
            return frameRect
        }
        let safeFrame = safeFrameProvider?(resolvedScreen)
            ?? QuakeTerminalPlacement.safePlacementFrame(on: resolvedScreen)
        return QuakeTerminalGeometryPolicy.clampedInteractiveFrame(frameRect, in: safeFrame)
    }
}
