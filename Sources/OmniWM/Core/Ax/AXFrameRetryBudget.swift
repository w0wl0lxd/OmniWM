// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

struct AXFrameRetryBudget {
    static let timeoutDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]

    private(set) var remaining = 1
    private var timeouts = 0

    mutating func nextDelay(after reason: AXFrameWriteFailureReason?) -> Duration? {
        if reason == .timedOut {
            guard timeouts < Self.timeoutDelays.count else { return nil }
            defer { timeouts += 1 }
            return Self.timeoutDelays[timeouts]
        }
        guard remaining > 0 else { return nil }
        remaining -= 1
        return .zero
    }
}
