// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension NiriLayoutHandler {
    func animateAfterRemoval(
        from oldFrames: [WindowToken: CGRect],
        excluding excludedTokens: Set<WindowToken>,
        pass: NiriLayoutPass
    ) -> Bool {
        let newFrames = pass.engine.captureWindowFrames(in: pass.wsId, excluding: excludedTokens)
        let movesTriggered = pass.engine.triggerMoveAnimations(
            in: pass.wsId,
            oldFrames: oldFrames,
            newFrames: newFrames,
            motion: pass.motion
        )
        let sizesTriggered = pass.engine.animateFilledSizeChanges(
            in: pass.wsId,
            oldFrames: oldFrames,
            newFrames: newFrames,
            motion: pass.motion,
            orientation: pass.orientation
        )
        let animationsTriggered = movesTriggered || sizesTriggered
        let hasWindowAnimations = pass.engine.hasAnyWindowAnimationsRunning(in: pass.wsId)
        let hasColumnAnimations = pass.engine.hasAnyColumnAnimationsRunning(in: pass.wsId)
        return animationsTriggered || hasWindowAnimations || hasColumnAnimations
    }

    func animateStacksAfterExclusion(
        from oldFrames: [WindowToken: CGRect],
        excluding excludedTokens: Set<WindowToken>,
        pass: NiriLayoutPass
    ) -> Bool {
        let newFrames = pass.engine.captureWindowFrames(in: pass.wsId, excluding: excludedTokens)
        let startTime = pass.engine.root(for: pass.wsId)?.animationStartTime(clock: pass.engine.animationClock)
        var moved = false
        for (token, oldFrame) in oldFrames {
            guard let newFrame = newFrames[token] else { continue }
            let shift = pass.orientation == .horizontal
                ? oldFrame.minY - newFrame.minY : oldFrame.minX - newFrame.minX
            guard abs(shift) > 1, let window = pass.engine.findNode(for: token, in: pass.wsId) else { continue }
            window.animateMoveFrom(
                displacement: pass.orientation == .horizontal ? CGPoint(x: 0, y: shift) : CGPoint(x: shift, y: 0),
                clock: pass.engine.animationClock,
                startTime: startTime,
                config: pass.motion.scaled(pass.engine.windowMovementAnimationConfig),
                displayRefreshRate: pass.engine.displayRefreshRate(in: pass.wsId),
                animated: pass.motion.animationsEnabled
            )
            moved = true
        }
        let resized = pass.engine.animateFilledSizeChanges(
            in: pass.wsId,
            oldFrames: oldFrames,
            newFrames: newFrames,
            motion: pass.motion,
            orientation: pass.orientation
        )
        return moved || resized
    }
}
