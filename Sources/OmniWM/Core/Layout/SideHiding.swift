// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

enum HideSide {
    case left
    case right
}

enum AxisHideEdge {
    case minimum
    case maximum

    init(encodedHideSide: HideSide) {
        switch encodedHideSide {
        case .left:
            self = .minimum
        case .right:
            self = .maximum
        }
    }

    var encodedHideSide: HideSide {
        switch self {
        case .minimum:
            .left
        case .maximum:
            .right
        }
    }

    var opposite: AxisHideEdge {
        switch self {
        case .minimum:
            .maximum
        case .maximum:
            .minimum
        }
    }
}

struct HiddenPlacementMonitorContext {
    let id: Monitor.ID
    let frame: CGRect
    let visibleFrame: CGRect

    var canHostParkedWindows: Bool {
        id.displayId != kCGNullDirectDisplay
    }

    init(id: Monitor.ID, frame: CGRect, visibleFrame: CGRect) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
    }

    init(withheld display: ExternalDisplayBounds) {
        self.init(
            id: Monitor.ID(displayId: kCGNullDirectDisplay), frame: display.appKit, visibleFrame: display.appKit
        )
    }

    init(_ monitor: borrowing Monitor) {
        self.init(id: monitor.id, frame: monitor.frame, visibleFrame: monitor.visibleFrame)
    }

    init(_ monitor: NiriMonitor) {
        self.init(id: monitor.id, frame: monitor.frame, visibleFrame: monitor.visibleFrame)
    }
}

struct ParkingEdgeReservationKey: Hashable, Sendable {
    let monitorId: Monitor.ID
    let edge: AxisHideEdge
}

struct HiddenWindowPlacement: Equatable {
    let requestedEdge: AxisHideEdge
    let resolvedEdge: AxisHideEdge
    let origin: CGPoint
    let hostMonitorId: Monitor.ID
    let placementCost: CGFloat

    init(
        requestedEdge: AxisHideEdge,
        resolvedEdge: AxisHideEdge,
        origin: CGPoint,
        hostMonitorId: Monitor.ID = Monitor.ID(displayId: 0),
        placementCost: CGFloat = 0
    ) {
        self.requestedEdge = requestedEdge
        self.resolvedEdge = resolvedEdge
        self.origin = origin
        self.hostMonitorId = hostMonitorId
        self.placementCost = placementCost
    }

    func frame(for size: CGSize) -> CGRect {
        CGRect(origin: origin, size: size)
    }
}

struct HiddenWindowPlacementResolver {
    private struct ParkingRequest {
        let size: CGSize
        let requestedEdge: AxisHideEdge
        let reveal: CGFloat
        let orientation: Monitor.Orientation
    }

    private struct OrthogonalSpan {
        let lower: CGFloat
        let upper: CGFloat
        let length: CGFloat
    }

    private struct OuterDisplayRank: Comparable {
        let encroachment: CGFloat
        let distance: CGFloat
        let edgePenalty: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.encroachment != rhs.encroachment { return lhs.encroachment < rhs.encroachment }
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            return lhs.edgePenalty < rhs.edgePenalty
        }
    }

    private let monitor: HiddenPlacementMonitorContext
    private let monitors: [HiddenPlacementMonitorContext]

    private let obstacles: [ExternalDisplayBounds]
    private let keepAliveReservations: [ParkingEdgeReservationKey: ParkingEdgeKeepAliveReservation]?

    init(
        monitor: HiddenPlacementMonitorContext,
        monitors: [HiddenPlacementMonitorContext],
        obstacles: [ExternalDisplayBounds] = [],
        keepAliveReservations: [ParkingEdgeReservationKey: ParkingEdgeKeepAliveReservation]? = nil
    ) {
        self.monitor = monitor
        self.monitors = monitors
        self.obstacles = obstacles
        self.keepAliveReservations = keepAliveReservations
    }

    static func effectiveReveal(baseReveal: CGFloat) -> CGFloat {
        baseReveal > 0 ? 1 : 0
    }

    @inline(__always)
    private func isClear(
        at origin: CGFloat,
        for request: ParkingRequest,
        best: inout (placement: HiddenWindowPlacement, cost: CGFloat)
    ) -> Bool {
        let candidate = edgePlacement(for: request, orthogonalOrigin: origin)
        if candidate.cost < best.cost { best = candidate }
        return best.cost == 0
    }

    func placement(
        for size: CGSize,
        requestedEdge: AxisHideEdge,
        orthogonalOrigin: CGFloat,
        baseReveal: CGFloat,
        orientation: Monitor.Orientation
    ) -> HiddenWindowPlacement {
        let request = ParkingRequest(
            size: size,
            requestedEdge: requestedEdge,
            reveal: Self.effectiveReveal(baseReveal: baseReveal),
            orientation: orientation
        )
        var best = edgePlacement(for: request, orthogonalOrigin: orthogonalOrigin)
        guard best.cost > 0 else { return best.placement }

        let span = orientation == .horizontal
            ? OrthogonalSpan(lower: monitor.frame.minY, upper: monitor.frame.maxY, length: size.height)
            : OrthogonalSpan(lower: monitor.frame.minX, upper: monitor.frame.maxX, length: size.width)
        let fits = span.length <= span.upper - span.lower
        if fits, isClear(
            at: min(max(orthogonalOrigin, span.lower), span.upper - span.length),
            for: request,
            best: &best
        ) {
            return best.placement
        }
        if isClear(at: span.lower, for: request, best: &best) { return best.placement }
        if isClear(at: span.upper - span.length, for: request, best: &best) { return best.placement }

        if let outer = outerDisplayPlacement(for: request, fallbackOrigin: best.placement.origin),
           outer.placementCost < best.cost
        {
            return outer
        }
        return best.placement
    }

    private func edgePlacement(
        for request: ParkingRequest,
        orthogonalOrigin: CGFloat
    ) -> (placement: HiddenWindowPlacement, cost: CGFloat) {
        let primaryOrigin = origin(
            for: request.requestedEdge,
            on: monitor,
            orthogonalOrigin: orthogonalOrigin,
            request: request
        )
        let primaryCost = edgePlacementCost(
            for: primaryOrigin,
            size: request.size,
            on: monitor,
            edge: request.requestedEdge,
            orientation: request.orientation
        )
        let primary = HiddenWindowPlacement(
            requestedEdge: request.requestedEdge,
            resolvedEdge: request.requestedEdge,
            origin: primaryOrigin,
            hostMonitorId: monitor.id,
            placementCost: primaryCost
        )
        if primaryCost == 0 { return (primary, 0) }

        let alternateEdge = request.requestedEdge.opposite
        let alternateOrigin = origin(
            for: alternateEdge,
            on: monitor,
            orthogonalOrigin: orthogonalOrigin,
            request: request
        )
        let alternateCost = edgePlacementCost(
            for: alternateOrigin,
            size: request.size,
            on: monitor,
            edge: alternateEdge,
            orientation: request.orientation
        )
        if alternateCost < primaryCost {
            let alternate = HiddenWindowPlacement(
                requestedEdge: request.requestedEdge,
                resolvedEdge: alternateEdge,
                origin: alternateOrigin,
                hostMonitorId: monitor.id,
                placementCost: alternateCost
            )
            return (alternate, alternateCost)
        }
        return (primary, primaryCost)
    }

    private func outerDisplayPlacement(
        for request: ParkingRequest,
        fallbackOrigin: CGPoint
    ) -> HiddenWindowPlacement? {
        let orthogonalOrigin = request.orientation == .horizontal ? fallbackOrigin.y : fallbackOrigin.x
        var best: (placement: HiddenWindowPlacement, rank: OuterDisplayRank)?

        for host in monitors where host.id != monitor.id && host.canHostParkedWindows {
            for edge in [request.requestedEdge, request.requestedEdge.opposite] {
                let candidateOrigin = origin(
                    for: edge,
                    on: host,
                    orthogonalOrigin: orthogonalOrigin,
                    request: request
                )
                let rect = CGRect(origin: candidateOrigin, size: request.size)
                guard placementCost(for: rect, on: host) == 0 else { continue }
                let encroachment = keepAliveEncroachmentPenalty(
                    for: candidateOrigin,
                    size: request.size,
                    on: host,
                    edge: edge,
                    orientation: request.orientation
                )

                let distance: CGFloat = switch (request.orientation, edge) {
                case (.horizontal, .minimum): abs(host.frame.minX - monitor.frame.midX)
                case (.horizontal, .maximum): abs(host.frame.maxX - monitor.frame.midX)
                case (.vertical, .minimum): abs(host.frame.minY - monitor.frame.midY)
                case (.vertical, .maximum): abs(host.frame.maxY - monitor.frame.midY)
                }
                let rank = OuterDisplayRank(
                    encroachment: encroachment,
                    distance: distance,
                    edgePenalty: edge == request.requestedEdge ? 0 : 1
                )
                if best.map({ rank < $0.rank }) ?? true {
                    best = (
                        HiddenWindowPlacement(
                            requestedEdge: request.requestedEdge,
                            resolvedEdge: edge,
                            origin: candidateOrigin,
                            hostMonitorId: host.id,
                            placementCost: encroachment
                        ),
                        rank
                    )
                }
            }
        }

        return best?.placement
    }
}

extension HiddenWindowPlacementResolver {
    private static let cornerEncroachmentPenalty: CGFloat = 0.25

    fileprivate func clampedOrthogonalOrigin(
        _ orthogonalOrigin: CGFloat,
        size: CGSize,
        on host: HiddenPlacementMonitorContext,
        edge: AxisHideEdge,
        orientation: Monitor.Orientation
    ) -> CGFloat {
        guard orientation == .horizontal,
              let keepAliveReservations,
              !keepAliveReservations.isEmpty,
              let reservation = keepAliveReservations[ParkingEdgeReservationKey(monitorId: host.id, edge: edge)],
              !reservation.isEmpty
        else {
            return orthogonalOrigin
        }
        let visible = host.visibleFrame
        guard !visible.isNull, !visible.isInfinite, visible.size.hasFinitePositiveDimensions() else {
            return orthogonalOrigin
        }
        let top = reservation.sanitizedTop
        let bottom = reservation.sanitizedBottom
        var result = orthogonalOrigin
        let upperBound = visible.maxY - top - size.height
        if top > 0 {
            result = min(result, upperBound)
        }
        if bottom > 0 {
            let lowerBound = visible.minY + bottom
            if lowerBound <= upperBound {
                result = max(result, lowerBound)
            }
        }
        return result
    }

    fileprivate func edgePlacementCost(
        for candidateOrigin: CGPoint,
        size: CGSize,
        on host: HiddenPlacementMonitorContext,
        edge: AxisHideEdge,
        orientation: Monitor.Orientation
    ) -> CGFloat {
        let baseCost = placementCost(for: CGRect(origin: candidateOrigin, size: size), on: host)
        guard baseCost.isFinite else { return baseCost }
        return baseCost + keepAliveEncroachmentPenalty(
            for: candidateOrigin,
            size: size,
            on: host,
            edge: edge,
            orientation: orientation
        )
    }

    fileprivate func keepAliveEncroachmentPenalty(
        for candidateOrigin: CGPoint,
        size: CGSize,
        on host: HiddenPlacementMonitorContext,
        edge: AxisHideEdge,
        orientation: Monitor.Orientation
    ) -> CGFloat {
        guard orientation == .horizontal,
              let keepAliveReservations,
              !keepAliveReservations.isEmpty,
              let reservation = keepAliveReservations[ParkingEdgeReservationKey(monitorId: host.id, edge: edge)],
              !reservation.isEmpty
        else {
            return 0
        }
        let visible = host.visibleFrame
        guard !visible.isNull, !visible.isInfinite, visible.size.hasFinitePositiveDimensions() else {
            return 0
        }
        let top = reservation.sanitizedTop
        let bottom = reservation.sanitizedBottom
        var penalty: CGFloat = 0
        if bottom > 0, candidateOrigin.y < visible.minY + bottom {
            penalty += Self.cornerEncroachmentPenalty
        }
        if top > 0, candidateOrigin.y + size.height > visible.maxY - top {
            penalty += Self.cornerEncroachmentPenalty
        }
        return penalty
    }

    private func origin(
        for edge: AxisHideEdge,
        on host: HiddenPlacementMonitorContext,
        orthogonalOrigin: CGFloat,
        request: ParkingRequest
    ) -> CGPoint {
        let adjustedOrthogonal = clampedOrthogonalOrigin(
            orthogonalOrigin,
            size: request.size,
            on: host,
            edge: edge,
            orientation: request.orientation
        )
        switch request.orientation {
        case .horizontal:
            switch edge {
            case .minimum:
                return CGPoint(
                    x: host.frame.minX - request.size.width + request.reveal,
                    y: adjustedOrthogonal
                )
            case .maximum:
                return CGPoint(
                    x: host.frame.maxX - request.reveal,
                    y: adjustedOrthogonal
                )
            }
        case .vertical:
            switch edge {
            case .minimum:
                return CGPoint(
                    x: adjustedOrthogonal,
                    y: host.frame.minY - request.size.height + request.reveal
                )
            case .maximum:
                return CGPoint(
                    x: adjustedOrthogonal,
                    y: host.frame.maxY - request.reveal
                )
            }
        }
    }

    func isZeroCostPlacement(for rect: CGRect, on host: HiddenPlacementMonitorContext) -> Bool {
        placementCost(for: rect, on: host) == 0
    }

    fileprivate func placementCost(for rect: CGRect, on host: HiddenPlacementMonitorContext) -> CGFloat {
        rect.intersects(host.frame) ? overlapArea(for: rect, excluding: host.id) : .infinity
    }

    private func overlapArea(for rect: CGRect, excluding excludedId: Monitor.ID) -> CGFloat {
        var area: CGFloat = 0
        for other in monitors where other.id != excludedId {
            let intersection = rect.intersection(other.frame)
            if intersection.isNull { continue }
            area += intersection.width * intersection.height
        }
        for obstacle in obstacles {
            let intersection = rect.intersection(obstacle.appKit)
            if intersection.isNull { continue }
            area += intersection.width * intersection.height
        }
        return area
    }
}
