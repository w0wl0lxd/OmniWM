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
        let wasAnimating = window.isAnimating && window.isVisible
        stopAnimations(on: window)
        let generation = beginAnimationTransition()
        let duration = effectiveAnimationDuration

        if let customFrame = customFrame() {
            animateCustomIn(
                window: window,
                customFrame: customFrame,
                wasAnimating: wasAnimating,
                generation: generation,
                orderFront: orderFront,
                completion: completion
            )
            return true
        }

        let placement = QuakeTerminalPlacement(settings: settings, on: screen, topBarBottom: topBarBottom)
        let progress = wasAnimating ? slideInProgress(for: window, on: screen, topBarBottom: topBarBottom) : nil
        if progress == nil {
            window.withUnconstrainedFrame { placement.setInitial(in: window) }
        } else {
            window.alphaValue = 1
        }
        window.level = .popUpMenu
        orderFront(window)

        if duration == 0 {
            window.withUnconstrainedFrame { placement.setFinal(in: window) }
            completion(.immediate)
            return false
        }

        let slideDuration = progress.map { Self.remainingDuration(duration, fraction: 1 - $0) } ?? duration
        runAnimation(
            on: window,
            duration: slideDuration,
            timingName: .easeOut,
            generation: generation,
            completion: completion
        ) {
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
        let wasAnimating = window.isAnimating && window.isVisible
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
            let fadeFraction = wasAnimating && window.alphaValue > 0 && window.alphaValue < 1
                ? Double(window.alphaValue)
                : 1
            let fadeDuration = Self.remainingDuration(duration, fraction: fadeFraction)
            runAnimation(
                on: window,
                duration: fadeDuration,
                timingName: .easeIn,
                generation: generation,
                completion: completion
            ) {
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

        let progress = wasAnimating ? slideInProgress(for: window, on: targetScreen, topBarBottom: topBarBottom) : nil
        let slideDuration = progress.map { Self.remainingDuration(duration, fraction: $0) } ?? duration
        runAnimation(
            on: window,
            duration: slideDuration,
            timingName: .easeIn,
            generation: generation,
            completion: completion
        ) {
            placement.setInitial(in: window.animator())
        }
    }

    private func animateCustomIn(
        window: QuakeTerminalWindow,
        customFrame: NSRect,
        wasAnimating: Bool = false,
        generation: UInt64,
        orderFront: (NSWindow) -> Void,
        completion: @escaping @MainActor (CompletionPhase) -> Void
    ) {
        let duration = effectiveAnimationDuration
        let resumingFade = wasAnimating && duration > 0 && window.alphaValue > 0 && window.alphaValue < 1
        if !resumingFade {
            window.alphaValue = duration == 0 ? 1 : 0
        }
        let fadeDuration = resumingFade
            ? Self.remainingDuration(duration, fraction: Double(1 - window.alphaValue))
            : duration
        window.withUnconstrainedFrame { window.setFrame(customFrame, display: true) }
        window.level = .popUpMenu
        orderFront(window)

        if duration == 0 {
            completion(.immediate)
            return
        }

        runAnimation(
            on: window,
            duration: fadeDuration,
            timingName: .easeOut,
            generation: generation,
            completion: completion
        ) {
            window.animator().alphaValue = 1
        }
    }

    private func slideInProgress(
        for window: QuakeTerminalWindow,
        on screen: NSScreen,
        topBarBottom: CGFloat?
    ) -> Double? {
        let visibleFrame = QuakeTerminalPlacement.safePlacementFrame(on: screen, topBarBottom: topBarBottom)
        let size = QuakeTerminalGeometryPolicy.configuredFrameSize(
            visibleFrame: visibleFrame,
            widthPercent: settings.quakeTerminal.widthPercent,
            heightPercent: settings.quakeTerminal.heightPercent
        )
        guard abs(window.frame.width - size.width) <= 1,
              abs(window.frame.height - size.height) <= 1
        else { return nil }
        let position = settings.quakeTerminal.position
        let initial = position.initialOrigin(visibleFrame: visibleFrame, windowSize: size)
        let final = position.finalOrigin(visibleFrame: visibleFrame, windowSize: size)
        let dx = final.x - initial.x
        let dy = final.y - initial.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 1 else { return nil }
        let origin = window.frame.origin
        let projected = Double(((origin.x - initial.x) * dx + (origin.y - initial.y) * dy) / lengthSquared)
        guard projected.isFinite, projected > 0, projected < 1 else { return nil }
        return projected
    }

    private static func remainingDuration(_ base: TimeInterval, fraction: Double) -> TimeInterval {
        guard base > 0, fraction.isFinite else { return base }
        let clamped = min(max(fraction, 0), 1)
        return max(min(base, 0.04), base * clamped)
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
        timingName: CAMediaTimingFunctionName = .easeIn,
        generation: UInt64,
        completion: @escaping @MainActor (CompletionPhase) -> Void,
        changes: () -> Void
    ) {
        window.isAnimating = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: timingName)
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
