// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct ObservedAxisHint: Equatable {
    let requested: CGFloat
    let observed: CGFloat

    func floor(for proposed: CGFloat, limit: CGFloat) -> CGFloat? {
        guard proposed >= requested - FrameTolerance.frameWrite else { return nil }
        return min(observed, limit)
    }

    func packed(_ proposed: CGFloat, limit: CGFloat) -> CGFloat {
        floor(for: proposed, limit: limit).map { max(proposed, $0) } ?? proposed
    }

    func isWithinFrameTolerance(of other: ObservedAxisHint) -> Bool {
        abs(requested - other.requested) <= FrameTolerance.frameWrite
            && abs(observed - other.observed) <= FrameTolerance.frameWrite
    }

    var traceDescription: String {
        String(format: "%.1f→%.1f", requested, observed)
    }
}

struct ObservedPackingHints: Equatable {
    var width: ObservedAxisHint?
    var height: ObservedAxisHint?

    static let none = ObservedPackingHints()

    var isEmpty: Bool {
        width == nil && height == nil
    }

    func primary(for orientation: Monitor.Orientation) -> ObservedAxisHint? {
        orientation == .horizontal ? width : height
    }

    func secondary(for orientation: Monitor.Orientation) -> ObservedAxisHint? {
        orientation == .horizontal ? height : width
    }

    func isWithinFrameTolerance(of other: ObservedPackingHints) -> Bool {
        Self.matches(width, other.width) && Self.matches(height, other.height)
    }

    private static func matches(_ lhs: ObservedAxisHint?, _ rhs: ObservedAxisHint?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.isWithinFrameTolerance(of: rhs)
        default: false
        }
    }
}

struct ObservedSizeEvidence: Equatable {
    var minSize = CGSize(width: 1, height: 1)
    var hints = ObservedPackingHints.none
    // The largest requested size of a probe that cleared a learned minimum, per axis. Zero means no probe.
    // A refused probe at a size also refuses every smaller size, so a request at or below the kept
    // target does not probe again. A larger request can still probe.
    var probedTarget = CGSize.zero

    var isEmpty: Bool {
        minSize.width <= 1 && minSize.height <= 1 && hints.isEmpty && probedTarget == .zero
    }

    func isWithinFrameTolerance(of other: ObservedSizeEvidence) -> Bool {
        minSize.isWithinFrameTolerance(of: other.minSize) && hints.isWithinFrameTolerance(of: other.hints)
            && probedTarget.isWithinFrameTolerance(of: other.probedTarget)
    }

    // A layout cannot request less than a learned minimum, so the window never gets the chance to
    // report that the minimum is gone. Clear the minimum on one axis once. The next verified write
    // either relaxes the evidence or learns the minimum again. `floor` is the minimum that comes from
    // the Accessibility API or from a rule. Those minimums stay in force.
    mutating func beginMinimumProbe(
        orientation: Monitor.Orientation,
        requested: CGFloat,
        floor: CGFloat
    ) -> Bool {
        let learned = orientation == .horizontal ? minSize.width : minSize.height
        let probed = orientation == .horizontal ? probedTarget.width : probedTarget.height
        guard learned > requested + FrameTolerance.frameWrite,
              learned > floor + FrameTolerance.frameWrite,
              requested > probed + FrameTolerance.frameWrite
        else { return false }
        if orientation == .horizontal {
            minSize.width = 1
            probedTarget.width = max(probed, requested)
        } else {
            minSize.height = 1
            probedTarget.height = max(probed, requested)
        }
        return true
    }

    var traceDescription: String {
        var parts: [String] = []
        if minSize.width > 1 || minSize.height > 1 {
            parts.append(String(format: "minSize=%.1fx%.1f", minSize.width, minSize.height))
        }
        if let width = hints.width {
            parts.append("widthHint=\(width.traceDescription)")
        }
        if let height = hints.height {
            parts.append("heightHint=\(height.traceDescription)")
        }
        return parts.joined(separator: " ")
    }
}
