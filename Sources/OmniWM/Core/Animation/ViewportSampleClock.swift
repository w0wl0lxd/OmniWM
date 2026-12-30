// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct ViewportSampleClock {
    private static let maximumStepFrames = 2.0
    // Past this the display is not ticking, for example while it sleeps, so the scroll follows real time.
    private static let holdLimit: TimeInterval = 1
    // Later stalls and retargets share one allowance, so held keys still keep up under load.
    private static let delayBudget: TimeInterval = 0.1

    private(set) var time = -TimeInterval.infinity
    private(set) var isHeld = false
    private var holdsRetarget = false
    private var lag: TimeInterval = 0
    private var extraDelay: TimeInterval = 0

    // Stops the clock at the commit of a programmatic scroll until a tick draws its first frame.
    mutating func hold(at commitTime: TimeInterval, isRetarget: Bool) {
        guard commitTime.isFinite else { return }
        time = max(commitTime, time)
        if !isHeld { holdsRetarget = isRetarget }
        isHeld = true
    }

    mutating func read(at mediaTime: TimeInterval) -> TimeInterval {
        guard mediaTime.isFinite else { return time.isFinite ? time : mediaTime }
        let now = mediaTime - lag
        if isHeld, now - time < Self.holdLimit { return time }
        isHeld = false
        time = max(now, time)
        return time
    }

    // Returns the stall that this tick took out of the motion. Without a frame interval it takes none.
    mutating func advance(
        to targetTime: TimeInterval, frameInterval: TimeInterval?, continuingSpring: Bool
    ) -> TimeInterval {
        guard targetTime.isFinite else { return 0 }
        var stall: TimeInterval = 0
        let elapsed = targetTime - lag - time
        if isHeld || continuingSpring,
           elapsed < Self.holdLimit,
           let frameInterval,
           frameInterval.isFinite,
           frameInterval > 0
        {
            stall = max(0, elapsed - Self.maximumStepFrames * frameInterval)
            if !isHeld || holdsRetarget {
                stall = min(stall, max(0, Self.delayBudget - extraDelay))
                extraDelay += stall
            }
        }
        isHeld = false
        lag += stall
        time = max(targetTime - lag, time)
        return stall
    }
}
