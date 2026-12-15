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

    private var effectiveAnimationDuration: TimeInterval {
        guard motionPolicy.animationsEnabled else { return 0 }
        let duration = settings.quakeTerminal.animationDuration
        guard duration.isFinite, duration > 0 else { return 0 }
        return duration
    }

    func animateIn(
        window: QuakeTerminalWindow,
        screen: NSScreen,
        customFrame: () -> NSRect?,
        orderFront: (NSWindow) -> Void,
        completion: @escaping @MainActor (CompletionPhase) -> Void
    ) {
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
            return
        }

        let placement = QuakeTerminalPlacement(
            position: settings.quakeTerminal.position,
            on: screen,
            widthPercent: settings.quakeTerminal.widthPercent,
            heightPercent: settings.quakeTerminal.heightPercent
        )

        placement.setInitial(in: window)
        window.level = .popUpMenu
        orderFront(window)

        if duration == 0 {
            window.isAnimating = false
            placement.setFinal(in: window)
            completion(.immediate)
            return
        }

        window.isAnimating = true
        runAnimation(duration: duration, generation: generation, completion: completion) {
            placement.setFinal(in: window.animator())
        }
    }

    func animateOut(
        window: QuakeTerminalWindow,
        screen: () -> NSScreen?,
        completion: @escaping @MainActor (CompletionPhase) -> Void
    ) {
        let generation = beginAnimationTransition()
        let duration = effectiveAnimationDuration
        window.level = .popUpMenu

        guard let targetScreen = screen() else {
            window.isAnimating = false
            completion(.immediate)
            return
        }

        if shouldFadeOut(on: targetScreen) {
            if duration == 0 {
                window.isAnimating = false
                completion(.immediate)
                return
            }
            window.isAnimating = true
            runAnimation(duration: duration, generation: generation, completion: completion) {
                window.animator().alphaValue = 0
            }
            return
        }

        let placement = QuakeTerminalPlacement(
            position: settings.quakeTerminal.position,
            on: targetScreen,
            widthPercent: settings.quakeTerminal.widthPercent,
            heightPercent: settings.quakeTerminal.heightPercent
        )

        if duration == 0 {
            window.isAnimating = false
            placement.setInitial(in: window)
            completion(.immediate)
            return
        }

        window.isAnimating = true
        runAnimation(duration: duration, generation: generation, completion: completion) {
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
        window.setFrame(customFrame, display: false)
        window.level = .popUpMenu
        orderFront(window)

        if duration == 0 {
            window.isAnimating = false
            completion(.immediate)
            return
        }

        window.alphaValue = 0
        window.isAnimating = true
        runAnimation(duration: duration, generation: generation, completion: completion) {
            window.animator().alphaValue = 1
        }
    }

    private func shouldFadeOut(on screen: NSScreen) -> Bool {
        guard settings.quakeTerminalUseCustomFrame,
              let frame = QuakeTerminalGeometryPolicy.normalizedCustomFrame(settings.quakeTerminalCustomFrame)
        else { return false }
        return QuakeTerminalGeometryPolicy.customFrameFits(frame, in: screen.frame)
    }

    private func runAnimation(
        duration: TimeInterval,
        generation: UInt64,
        completion: @escaping @MainActor (CompletionPhase) -> Void,
        changes: () -> Void
    ) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            changes()
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.animationGeneration == generation else { return }
                completion(.animated)
            }
        })
    }

    private func beginAnimationTransition() -> UInt64 {
        animationGeneration &+= 1
        return animationGeneration
    }
}
