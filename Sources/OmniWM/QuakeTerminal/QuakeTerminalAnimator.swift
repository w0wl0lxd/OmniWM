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

    func stopAnimations(on window: QuakeTerminalWindow?) {
        animationGeneration &+= 1
        guard let window else { return }
        let currentFrame = window.frame
        let currentAlpha = window.alphaValue
        window.allowsUnconstrainedFrame = true
        defer { window.allowsUnconstrainedFrame = false }
        window.isAnimating = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            window.animator().setFrame(currentFrame, display: false)
            window.animator().alphaValue = currentAlpha
        }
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
        let duration = effectiveAnimationDuration()

        if let customFrame = customFrame() {
            window.alphaValue = duration > 0 ? 0 : 1
            applyUnconstrained(on: window) { window.setFrame(customFrame, display: true) }
            window.level = .popUpMenu
            orderFront(window)

            if duration <= 0 {
                completion(.immediate)
                return true
            }

            runTransition(
                on: window,
                duration: duration,
                generation: generation,
                changes: { window.animator().alphaValue = 1 },
                completion: completion
            )
            return true
        }

        let placement = makePlacement(on: screen, topBarBottom: topBarBottom)
        applyUnconstrained(on: window) { placement.setInitial(in: window) }
        window.level = .popUpMenu
        orderFront(window)

        if duration <= 0 {
            applyUnconstrained(on: window) { placement.setFinal(in: window) }
            completion(.immediate)
            return false
        }

        runTransition(
            on: window,
            duration: duration,
            generation: generation,
            changes: { placement.setFinal(in: window.animator()) },
            completion: completion
        )
        return false
    }

    func animateOut(
        window: QuakeTerminalWindow,
        screen: () -> NSScreen,
        topBarBottom: CGFloat? = nil,
        useCustomFrame: Bool? = nil,
        completion: @escaping @MainActor (CompletionPhase) -> Void
    ) {
        stopAnimations(on: window)
        let generation = beginAnimationTransition()
        let duration = effectiveAnimationDuration()
        let fadeOnly = useCustomFrame ?? settings.quakeTerminalUseCustomFrame

        window.level = .popUpMenu

        if fadeOnly {
            if duration <= 0 {
                completion(.immediate)
                return
            }

            runTransition(
                on: window,
                duration: duration,
                generation: generation,
                changes: { window.animator().alphaValue = 0 },
                completion: completion
            )
            return
        }

        let placement = makePlacement(on: screen(), topBarBottom: topBarBottom)

        if duration <= 0 {
            applyUnconstrained(on: window) { placement.setInitial(in: window) }
            completion(.immediate)
            return
        }

        runTransition(
            on: window,
            duration: duration,
            generation: generation,
            changes: { placement.setInitial(in: window.animator()) },
            completion: completion
        )
    }

    private func makePlacement(on screen: NSScreen, topBarBottom: CGFloat?) -> QuakeTerminalPlacement {
        QuakeTerminalPlacement(
            position: settings.quakeTerminal.position,
            on: screen,
            widthPercent: settings.quakeTerminal.widthPercent,
            heightPercent: settings.quakeTerminal.heightPercent,
            topBarBottom: topBarBottom
        )
    }

    private func applyUnconstrained(on window: QuakeTerminalWindow, _ body: () -> Void) {
        window.allowsUnconstrainedFrame = true
        defer { window.allowsUnconstrainedFrame = false }
        body()
    }

    private func runTransition(
        on window: QuakeTerminalWindow,
        duration: Double,
        generation: UInt64,
        changes: () -> Void,
        completion: @escaping @MainActor (CompletionPhase) -> Void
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

    private func effectiveAnimationDuration() -> Double {
        guard motionPolicy.animationsEnabled else { return 0 }
        return QuakeTerminalGeometryPolicy.normalizedAnimationDuration(settings.quakeTerminal.animationDuration)
    }

    private func beginAnimationTransition() -> UInt64 {
        animationGeneration &+= 1
        return animationGeneration
    }
}
