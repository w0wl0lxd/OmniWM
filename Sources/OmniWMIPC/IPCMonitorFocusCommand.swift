// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

public enum IPCMonitorFocusCommand: String, CaseIterable, Hashable, Sendable {
    case previous = "focus-monitor-previous"
    case next = "focus-monitor-next"
    case last = "focus-monitor-last"
    case left = "focus-monitor-left"
    case right = "focus-monitor-right"
    case up = "focus-monitor-up"
    case down = "focus-monitor-down"
}
