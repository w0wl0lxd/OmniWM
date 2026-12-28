// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class ShellPopoutPanel: ShellFocusPanel {
    private let chrome: ShellChromeView
    private var morphs = 0
    private var hideGeneration = 0
    private var isHiding = false
    static let morphPosition = "morph.position"
    static let morphBounds = "morph.bounds"

    init(content: NSView) {
        chrome = ShellChromeView(content: content)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
        contentView = chrome
        if windowNumber > 0 {
            SkyLight.shared.excludeFromScreencaptureWindowSelection(UInt32(windowNumber))
        }
    }

    var showsGlass: Bool {
        chrome.showsGlass
    }

    func show(
        frame: CGRect,
        content contentFrame: CGRect? = nil,
        level: NSWindow.Level,
        chrome: ShellPopoutChrome,
        fadeDuration: TimeInterval?,
        from start: CGRect? = nil,
        morph: ShellAnimation? = nil
    ) {
        let wasHiding = isHiding
        hideGeneration += 1
        isHiding = false
        self.chrome.apply(chrome, masksContent: contentFrame == nil)
        hasShadow = !chrome.clear && contentFrame == nil
        self.level = level
        morphs += 1
        let inner = contentFrame ?? CGRect(origin: .zero, size: frame.size)
        if let morph, isVisible, !wasHiding, self.frame != frame {
            let shown = self.chrome.content.layer?.presentation()?.frame ?? self.chrome.content.frame
            self.morph(from: (self.frame, shown), to: (frame, inner), animation: morph)
            return
        }
        setFrame(frame, display: true)
        for view in self.chrome.layers {
            view.layer?.removeAnimation(forKey: Self.morphPosition)
            view.layer?.removeAnimation(forKey: Self.morphBounds)
            view.frame = inner
        }
        guard !isVisible || wasHiding else { return }
        orderIn(frame: frame, from: start, fadeDuration: fadeDuration, interruptingHide: wasHiding)
    }

    private func orderIn(
        frame: CGRect,
        from start: CGRect?,
        fadeDuration: TimeInterval?,
        interruptingHide: Bool = false
    ) {
        ignoresMouseEvents = false
        OwnedWindowRegistry.shared.register(
            self,
            surfaceId: "shell-widget-popout-\(ObjectIdentifier(self))",
            policy: SurfacePolicy(
                kind: .workspaceBar,
                hitTestPolicy: .interactive,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )
        if let fadeDuration {
            if !interruptingHide {
                alphaValue = 0
                if let start {
                    setFrame(start, display: false)
                }
            }
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = fadeDuration
                animator().alphaValue = 1
                if !interruptingHide, start != nil {
                    animator().setFrame(frame, display: true)
                }
            }
        } else {
            if interruptingHide {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    animator().alphaValue = 1
                }
            }
            alphaValue = 1
            orderFrontRegardless()
        }
    }

    private func morph(
        from previous: (frame: CGRect, inner: CGRect),
        to target: (frame: CGRect, inner: CGRect),
        animation: ShellAnimation
    ) {
        let union = previous.frame.union(target.frame)
        let start = previous.inner.offsetBy(dx: previous.frame.minX - union.minX, dy: previous.frame.minY - union.minY)
        let end = target.inner.offsetBy(dx: target.frame.minX - union.minX, dy: target.frame.minY - union.minY)
        let generation = morphs
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                self?.finishMorph(generation, at: target)
            }
        }
        setFrame(union, display: true)
        for view in chrome.layers {
            view.frame = start
            guard let layer = view.layer else {
                view.frame = end
                continue
            }
            let from = (position: layer.position, bounds: layer.bounds)
            view.frame = end
            for (keyPath, value) in [
                ("position", NSValue(point: from.position)),
                ("bounds", NSValue(rect: from.bounds))
            ] {
                let move = animation.keyframes(keyPath, from: value, on: layer) ?? {
                    let basic = animation.make(keyPath)
                    basic.fromValue = value
                    return basic
                }()
                layer.add(move, forKey: keyPath == "position" ? Self.morphPosition : Self.morphBounds)
            }
        }
        CATransaction.commit()
    }

    private func finishMorph(_ generation: Int, at target: (frame: CGRect, inner: CGRect)) {
        guard generation == morphs else { return }
        setFrame(target.frame, display: true)
        for view in chrome.layers {
            view.frame = target.inner
        }
    }

    func hide(
        fadeDuration: TimeInterval?,
        holdsUntilEnd: Bool = false,
        onHidden: @escaping @MainActor () -> Void = {}
    ) {
        guard isVisible else {
            if isHiding {
                hideGeneration += 1
                isHiding = false
                ignoresMouseEvents = false
            }
            return
        }
        let wasHiding = isHiding
        hideGeneration += 1
        OwnedWindowRegistry.shared.unregister(self)
        guard let fadeDuration else {
            isHiding = false
            ignoresMouseEvents = false
            orderOut(nil)
            if wasHiding {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    animator().alphaValue = 1
                }
                alphaValue = 1
            }
            return
        }
        let generation = hideGeneration
        isHiding = true
        ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            if holdsUntilEnd {
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.9, 0, 1, 1)
            }
            animator().alphaValue = 0
        } completionHandler: { [self] in
            Task { @MainActor in
                guard generation == hideGeneration else { return }
                isHiding = false
                ignoresMouseEvents = false
                orderOut(nil)
                onHidden()
            }
        }
    }
}
