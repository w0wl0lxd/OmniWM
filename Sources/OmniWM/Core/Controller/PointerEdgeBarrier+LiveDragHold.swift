// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct LiveDragHold: Equatable, Sendable {
    enum Decision: Equatable {
        case pass
        case hold(CGPoint)
        case cross(destination: CGPoint, target: Monitor.ID)
        case letThrough(CGPoint)
    }

    struct Push: Equatable, Sendable {
        var distance: CGFloat = 0
        var heldSince: UInt64?
    }

    static let flickDistance: CGFloat = 40
    static let settleNs: UInt64 = 400_000_000

    let monitorId: Monitor.ID
    let heldDirections: Set<Direction>

    func decide(
        location: CGPoint,
        motionX: CGFloat,
        motionY: CGFloat = 0,
        now: UInt64,
        push: inout Push,
        topology: PointerEdgeTopology
    ) -> Decision {
        let inset = topology.margin + 1
        guard let source = topology.monitor(monitorId),
              let direction = heldDirection(at: location, in: source.frame, inset: inset)
        else {
            push = Push()
            return .pass
        }
        let frame = source.frame
        let horizontal = direction == .left || direction == .right
        let positive = direction == .right || direction == .up
        let primary = horizontal ? location.x : location.y
        let secondary = horizontal ? location.y : location.x
        let minimum = horizontal ? frame.minX : frame.minY
        let maximum = horizontal ? frame.maxX : frame.maxY
        let motion = horizontal ? motionX : motionY
        let overshoot = positive ? primary - maximum : minimum - primary
        guard overshoot <= abs(motion) + inset,
              secondary >= (horizontal ? frame.minY : frame.minX),
              secondary <= (horizontal ? frame.maxY : frame.maxX),
              let target = topology.edges[.init(monitorId: source.id, direction: direction)]?.target,
              topology.warpsPointer || Self.shares(target.frame, frame, direction, at: secondary)
        else {
            push = Push()
            return .pass
        }
        let heldPrimary = positive ? maximum - inset : minimum + inset
        let held = horizontal ? CGPoint(x: heldPrimary, y: secondary) : CGPoint(x: secondary, y: heldPrimary)
        let outward = positive ? motion : -motion
        if let since = push.heldSince {
            if now >= since + Self.settleNs { push.distance = max(0, push.distance + outward) }
        } else {
            push.heldSince = now
            if outward >= Self.flickDistance { push.distance = PointerEdgeTopology.pushDistance }
        }
        guard push.distance >= PointerEdgeTopology.pushDistance else { return .hold(held) }
        push = Push()
        guard topology.warpsPointer else {
            let past = positive ? max(primary, maximum) : min(primary, minimum - 1)
            return .letThrough(horizontal ? CGPoint(x: past, y: secondary) : CGPoint(x: secondary, y: past))
        }
        let zone = MouseWarpGeometry.crossing(toward: direction, location: held, frame: frame)
        return .cross(
            destination: MouseWarpGeometry.destinationPoint(
                from: source, to: target, crossing: zone, alignment: topology.alignment, margin: topology.margin
            ),
            target: target.id
        )
    }

    private func heldDirection(at location: CGPoint, in frame: CGRect, inset: CGFloat) -> Direction? {
        if location.x >= frame.maxX - inset, heldDirections.contains(.right) { return .right }
        if location.x <= frame.minX + inset, heldDirections.contains(.left) { return .left }
        if location.y >= frame.maxY - inset, heldDirections.contains(.up) { return .up }
        if location.y <= frame.minY + inset, heldDirections.contains(.down) { return .down }
        return nil
    }

    private static func shares(
        _ target: CGRect,
        _ frame: CGRect,
        _ direction: Direction,
        at secondary: CGFloat
    ) -> Bool {
        let horizontal = direction == .left || direction == .right
        let seam = switch direction {
        case .right: target.minX - frame.maxX
        case .left: frame.minX - target.maxX
        case .up: target.minY - frame.maxY
        case .down: frame.minY - target.maxY
        }
        return abs(seam) <= FrameTolerance.screenMatch
            && secondary >= (horizontal ? max(frame.minY, target.minY) : max(frame.minX, target.minX))
            && secondary <= (horizontal ? min(frame.maxY, target.maxY) : min(frame.maxX, target.maxX))
    }
}
