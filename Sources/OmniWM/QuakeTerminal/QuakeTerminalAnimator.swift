// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Cocoa
import GhosttyKit

@MainActor
final class QuakeTerminalAnimator {
    enum CompletionPhase { case immediate, animated }
    private let settings: SettingsStore
    private let motionPolicy: MotionPolicy
    private var animationGeneration: UInt64 = 0

    init(settings: SettingsStore, motionPolicy: MotionPolicy) {
        self.settings = settings
        self.motionPolicy = motionPolicy
    }

    func invalidate() {
        animationGeneration &+= 1
    }

    func stopAnimations(on window: QuakeTerminalWindow?) {
        invalidate()
        guard let window else { return }
        let currentFrame = window.frame
        let currentAlpha = window.alphaValue
        window.isAnimating = false
        window.withUnconstrainedFrame {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                window.animator().setFrame(currentFrame, display: false)
                window.animator().alphaValue = currentAlpha
            }
        }
    }

    private var effectiveAnimationDuration: TimeInterval {
        guard motionPolicy.animationsEnabled else { return 0 }
        return QuakeTerminalGeometryPolicy.normalizedAnimationDuration(settings.quakeTerminal.animationDuration)
    }

    @discardableResult
    func animateIn(
        window: QuakeTerminalWindow,
        screen: NSScreen,
        topBarBottom: CGFloat? = nil,
        customFrame: () -> NSRect?,
        orderFront: (NSWindow) -> Void,
        completion: @escaping @MainActor (CompletionPhase) -> Void
    ) -> Bool {
        stopAnimations(on: window)
        let generation = beginAnimationTransition()
        let duration = effectiveAnimationDuration

        if let customFrame = customFrame() {
            animateCustomIn(
                window: window,
                customFrame: customFrame,
                generation: generation,
                orderFront: orderFront,
                completion: completion
            )
            return true
        }

        let placement = QuakeTerminalPlacement(settings: settings, on: screen, topBarBottom: topBarBottom)
        window.withUnconstrainedFrame { placement.setInitial(in: window) }
        window.level = .popUpMenu
        orderFront(window)

        if duration == 0 {
            window.withUnconstrainedFrame { placement.setFinal(in: window) }
            completion(.immediate)
            return false
        }

        runAnimation(on: window, duration: duration, generation: generation, completion: completion) {
            placement.setFinal(in: window.animator())
        }
        return false
    }

    func animateOut(
        window: QuakeTerminalWindow,
        screen: () -> NSScreen?,
        topBarBottom: CGFloat? = nil,
        useCustomFrame: Bool? = nil,
        completion: @escaping @MainActor (CompletionPhase) -> Void
    ) {
        stopAnimations(on: window)
        let generation = beginAnimationTransition()
        let duration = effectiveAnimationDuration
        window.level = .popUpMenu

        guard let targetScreen = screen() else {
            completion(.immediate)
            return
        }

        if useCustomFrame ?? shouldFadeOut(on: targetScreen, topBarBottom: topBarBottom) {
            if duration == 0 {
                completion(.immediate)
                return
            }
            runAnimation(on: window, duration: duration, generation: generation, completion: completion) {
                window.animator().alphaValue = 0
            }
            return
        }

        let placement = QuakeTerminalPlacement(settings: settings, on: targetScreen, topBarBottom: topBarBottom)

        if duration == 0 {
            window.withUnconstrainedFrame { placement.setInitial(in: window) }
            completion(.immediate)
            return
        }

        runAnimation(on: window, duration: duration, generation: generation, completion: completion) {
            placement.setInitial(in: window.animator())
        }
    }

    private func animateCustomIn(
        window: QuakeTerminalWindow,
        customFrame: NSRect,
        generation: UInt64,
        orderFront: (NSWindow) -> Void,
        completion: @escaping @MainActor (CompletionPhase) -> Void
    ) {
        let duration = effectiveAnimationDuration
        window.alphaValue = duration == 0 ? 1 : 0
        window.withUnconstrainedFrame { window.setFrame(customFrame, display: true) }
        window.level = .popUpMenu
        orderFront(window)

        if duration == 0 {
            completion(.immediate)
            return
        }

        runAnimation(on: window, duration: duration, generation: generation, completion: completion) {
            window.animator().alphaValue = 1
        }
    }

    private func shouldFadeOut(on screen: NSScreen, topBarBottom: CGFloat?) -> Bool {
        guard settings.quakeTerminalUseCustomFrame,
              let frame = QuakeTerminalGeometryPolicy.normalizedCustomFrame(settings.quakeTerminalCustomFrame)
        else { return false }
        return QuakeTerminalGeometryPolicy.customFrameFits(
            frame,
            in: QuakeTerminalPlacement.safePlacementFrame(on: screen, topBarBottom: topBarBottom)
        )
    }

    private func runAnimation(
        on window: QuakeTerminalWindow,
        duration: TimeInterval,
        generation: UInt64,
        completion: @escaping @MainActor (CompletionPhase) -> Void,
        changes: () -> Void
    ) {
        window.isAnimating = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            changes()
        }, completionHandler: { [weak self, weak window] in
            Task { @MainActor in
                guard let self, self.animationGeneration == generation else { return }
                window?.isAnimating = false
                completion(.animated)
            }
        })
    }

    private func beginAnimationTransition() -> UInt64 {
        animationGeneration &+= 1
        return animationGeneration
    }
}
