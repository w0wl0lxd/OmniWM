// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

// Always-on, unlike BorderOpMetricsRecorder, which counts only during a trace capture.
struct ReconcilePassCounters: Equatable, Sendable {
    private(set) var borderOnly: UInt64 = 0
    private(set) var bordersAndBars: UInt64 = 0
    private(set) var fullScene: UInt64 = 0

    var total: UInt64 {
        borderOnly &+ bordersAndBars &+ fullScene
    }

    mutating func record(_ scope: SurfaceReconciler.ReconcileScope) {
        switch scope {
        case .borderOnly:
            borderOnly &+= 1
        case .bordersAndBars:
            bordersAndBars &+= 1
        case .fullScene:
            fullScene &+= 1
        }
    }

    mutating func reset() {
        self = ReconcilePassCounters()
    }

    func formatted() -> String {
        "borderOnly=\(borderOnly) bordersAndBars=\(bordersAndBars) fullScene=\(fullScene) total=\(total)"
    }
}
