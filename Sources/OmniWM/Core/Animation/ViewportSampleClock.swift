// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct ViewportSampleClock {
    // An on-time first tick lands within two frames of the commit.
    private static let openingFrames = 2.0
    // Past this the display is not ticking, for example while it sleeps, so the scroll follows real time.
    private static let holdLimit: TimeInterval = 1
    // Bounds what retargets add in one run, so held-down focus keys under load do not play in slow motion.
    private static let retargetBudget: TimeInterval = 0.1

    private(set) var time = -TimeInterval.infinity
    private(set) var isHeld = false
    private var holdsRetarget = false
    private var lag: TimeInterval = 0
    private var retargetLag: TimeInterval = 0

    // Stops the clock at the commit of a programmatic scroll until a tick draws its first frame.
    mutating func hold(at commitTime: TimeInterval, isRetarget: Bool) {
        guard commitTime.isFinite else { return }
        time = max(commitTime, time)
        if !isHeld { holdsRetarget = isRetarget }
        isHeld = true
    }

    mutating func read(at mediaTime: TimeInterval) -> TimeInterval {
        let now = mediaTime - lag
        if isHeld, now - time < Self.holdLimit { return time }
        isHeld = false
        time = max(now, time)
        return time
    }

    // Returns the stall that this tick took out of the motion. Without a frame interval it takes none.
    mutating func advance(to targetTime: TimeInterval, frameInterval: TimeInterval?) -> TimeInterval {
        var stall: TimeInterval = 0
        if isHeld, targetTime - lag - time < Self.holdLimit, let frameInterval, frameInterval > 0 {
            stall = max(0, targetTime - lag - time - Self.openingFrames * frameInterval)
            if holdsRetarget {
                stall = min(stall, max(0, Self.retargetBudget - retargetLag))
                retargetLag += stall
            }
        }
        isHeld = false
        lag += stall
        time = max(targetTime - lag, time)
        return stall
    }
}
