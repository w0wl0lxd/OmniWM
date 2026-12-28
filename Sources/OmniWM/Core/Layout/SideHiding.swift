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

    init(_ monitor: Monitor) {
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

struct KeepAliveParkingCandidate {
    let token: WindowToken
    let admission: UInt64
    let monitor: HiddenPlacementMonitorContext
    let requestedEdge: AxisHideEdge
    let preferredOrthogonalOrigin: CGFloat
    let size: CGSize
}

struct KeepAliveParkingPlan: Equatable {
    var placementsByToken: [WindowToken: HiddenWindowPlacement] = [:]
    var reservationsByEdge: [ParkingEdgeReservationKey: ParkingEdgeKeepAliveReservation] = [:]

    static let empty = Self()

    func maskReservations() -> [ParkingEdgeMaskKey: ParkingEdgeKeepAliveReservation] {
        var result: [ParkingEdgeMaskKey: ParkingEdgeKeepAliveReservation] = [:]
        result.reserveCapacity(reservationsByEdge.count)
        for (key, reservation) in reservationsByEdge where !reservation.isEmpty {
            let side: ParkingEdgeMaskKey.Side = key.edge == .minimum ? .left : .right
            result[ParkingEdgeMaskKey(monitorId: key.monitorId, side: side)] = reservation
        }
        return result
    }

    func monitorClearance(for monitorId: Monitor.ID) -> ParkingEdgeKeepAliveReservation {
        var clearance = ParkingEdgeKeepAliveReservation.zero
        if let left = reservationsByEdge[ParkingEdgeReservationKey(monitorId: monitorId, edge: .minimum)] {
            clearance.top = max(clearance.top, left.sanitizedTop)
            clearance.bottom = max(clearance.bottom, left.sanitizedBottom)
        }
        if let right = reservationsByEdge[ParkingEdgeReservationKey(monitorId: monitorId, edge: .maximum)] {
            clearance.top = max(clearance.top, right.sanitizedTop)
            clearance.bottom = max(clearance.bottom, right.sanitizedBottom)
        }
        return clearance
    }

    static func resolve(
        candidates: [KeepAliveParkingCandidate],
        monitors: [HiddenPlacementMonitorContext],
        obstacles: [ExternalDisplayBounds] = [],
        baseReveal: CGFloat = 1.0
    ) -> Self {
        guard !candidates.isEmpty else { return .empty }
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.admission != rhs.admission { return lhs.admission < rhs.admission }
            if lhs.token.windowId != rhs.token.windowId { return lhs.token.windowId < rhs.token.windowId }
            return lhs.token.pid < rhs.token.pid
        }
        var monitorsById: [Monitor.ID: HiddenPlacementMonitorContext] = [:]
        monitorsById.reserveCapacity(monitors.count)
        for context in monitors {
            monitorsById[context.id] = context
        }

        let reveal = HiddenWindowPlacementResolver.effectiveReveal(baseReveal: baseReveal)
        var plan = Self()
        var edgeStates: [ParkingEdgeReservationKey: EdgeAssignmentState] = [:]

        for candidate in sorted {
            guard candidate.size.width.isFinite, candidate.size.height.isFinite,
                  candidate.size.width > 0, candidate.size.height > 0
            else {
                continue
            }
            let resolver = HiddenWindowPlacementResolver(
                monitor: candidate.monitor,
                monitors: monitors,
                obstacles: obstacles
            )
            let base = resolver.placement(
                for: candidate.size,
                requestedEdge: candidate.requestedEdge,
                orthogonalOrigin: candidate.preferredOrthogonalOrigin,
                baseReveal: baseReveal,
                orientation: .horizontal
            )
            let candidateEdges = orderedZeroCostEdges(
                for: candidate,
                base: base,
                monitors: monitors,
                monitorsById: monitorsById,
                resolver: resolver,
                reveal: reveal
            )
            guard !candidateEdges.isEmpty else {
                plan.placementsByToken[candidate.token] = base
                continue
            }

            // Keep exempt windows on their own monitor's zero-cost outer edges first (balancing
            // across empty own-monitor outer edges before using a bottom corner on the same edge),
            // and only spill onto other monitors' outer edges when the own monitor has no zero-cost
            // edge or every own-monitor corner slot is full.
            let ownMonitorEdges = candidateEdges.filter { $0.host.id == candidate.monitor.id }
            let externalMonitorEdges = candidateEdges.filter { $0.host.id != candidate.monitor.id }

            func balancedByLoad(
                _ edges: [(host: HiddenPlacementMonitorContext, edge: AxisHideEdge)]
            ) -> [(host: HiddenPlacementMonitorContext, edge: AxisHideEdge)] {
                edges.enumerated().sorted { lhs, rhs in
                    let lhsKey = ParkingEdgeReservationKey(monitorId: lhs.element.host.id, edge: lhs.element.edge)
                    let rhsKey = ParkingEdgeReservationKey(monitorId: rhs.element.host.id, edge: rhs.element.edge)
                    let lhsCount = edgeStates[lhsKey]?.count ?? 0
                    let rhsCount = edgeStates[rhsKey]?.count ?? 0
                    if lhsCount != rhsCount { return lhsCount < rhsCount }
                    return lhs.offset < rhs.offset
                }.map(\.element)
            }

            let ownEmptyEdges = ownMonitorEdges.filter {
                let key = ParkingEdgeReservationKey(monitorId: $0.host.id, edge: $0.edge)
                return (edgeStates[key]?.count ?? 0) == 0
            }
            let ownFreeCornerEdges = ownMonitorEdges.filter {
                let key = ParkingEdgeReservationKey(monitorId: $0.host.id, edge: $0.edge)
                guard let state = edgeStates[key] else { return false }
                return state.count > 0 && (!state.hasTopCorner || !state.hasBottomCorner)
            }
            let ownOverflowEdges = ownMonitorEdges.filter {
                let key = ParkingEdgeReservationKey(monitorId: $0.host.id, edge: $0.edge)
                guard let state = edgeStates[key] else { return false }
                return state.hasTopCorner && state.hasBottomCorner
            }
            let balancedEdges = ownEmptyEdges
                + balancedByLoad(ownFreeCornerEdges)
                + balancedByLoad(externalMonitorEdges)
                + balancedByLoad(ownOverflowEdges)

            var assignedPlacement: HiddenWindowPlacement?
            for target in balancedEdges {
                let edgeKey = ParkingEdgeReservationKey(monitorId: target.host.id, edge: target.edge)
                var state = edgeStates[edgeKey] ?? EdgeAssignmentState()
                guard let slotOrigin = resolveKeepAliveSlotOrigin(
                    for: candidate.size,
                    on: target.host,
                    edge: target.edge,
                    state: &state,
                    resolver: resolver,
                    reveal: reveal
                ) else {
                    continue
                }
                edgeStates[edgeKey] = state
                // Each physical display edge only exposes at most one unoccluded 1pt corner slot
                // above and one below active tiled windows / the opaque parking mask body, so cap
                // per-edge corner reservations cleanly at 1pt per occupied corner.
                plan.reservationsByEdge[edgeKey] = ParkingEdgeKeepAliveReservation(
                    top: state.hasTopCorner ? 1 : 0,
                    bottom: state.hasBottomCorner ? 1 : 0
                )
                assignedPlacement = HiddenWindowPlacement(
                    requestedEdge: candidate.requestedEdge,
                    resolvedEdge: target.edge,
                    origin: slotOrigin,
                    hostMonitorId: target.host.id,
                    placementCost: 0
                )
                break
            }
            plan.placementsByToken[candidate.token] = assignedPlacement ?? base
        }

        return plan
    }

    private struct EdgeAssignmentState {
        var hasTopCorner = false
        var hasBottomCorner = false
        var placedVerticalSpans: [Range<CGFloat>] = []

        var count: Int {
            placedVerticalSpans.count
        }
    }

    private static func orderedZeroCostEdges(
        for candidate: KeepAliveParkingCandidate,
        base: HiddenWindowPlacement,
        monitors: [HiddenPlacementMonitorContext],
        monitorsById: [Monitor.ID: HiddenPlacementMonitorContext],
        resolver: HiddenWindowPlacementResolver,
        reveal: CGFloat
    ) -> [(host: HiddenPlacementMonitorContext, edge: AxisHideEdge)] {
        var ordered: [(host: HiddenPlacementMonitorContext, edge: AxisHideEdge)] = []
        var seen: Set<ParkingEdgeReservationKey> = []

        func appendIfEligible(_ host: HiddenPlacementMonitorContext, edge: AxisHideEdge) {
            guard !host.visibleFrame.isNull, !host.visibleFrame.isInfinite,
                  host.visibleFrame.size.hasFinitePositiveDimensions()
            else {
                return
            }
            let key = ParkingEdgeReservationKey(monitorId: host.id, edge: edge)
            guard seen.insert(key).inserted else { return }
            let x = edge == .minimum
                ? host.frame.minX - candidate.size.width + reveal
                : host.frame.maxX - reveal
            let topRect = CGRect(
                x: x,
                y: host.visibleFrame.maxY - candidate.size.height,
                width: candidate.size.width,
                height: candidate.size.height
            )
            let bottomRect = CGRect(
                x: x,
                y: min(host.visibleFrame.minY, host.visibleFrame.maxY - 1 - candidate.size.height),
                width: candidate.size.width,
                height: candidate.size.height
            )
            guard resolver.isZeroCostPlacement(for: topRect, on: host)
                || resolver.isZeroCostPlacement(for: bottomRect, on: host)
            else {
                return
            }
            ordered.append((host, edge))
        }

        if base.placementCost == 0, let baseHost = monitorsById[base.hostMonitorId] {
            appendIfEligible(baseHost, edge: base.resolvedEdge)
            appendIfEligible(baseHost, edge: base.resolvedEdge.opposite)
        }

        var otherCandidates: [(
            host: HiddenPlacementMonitorContext,
            edge: AxisHideEdge,
            distance: CGFloat,
            edgeRank: Int,
            monitorOrder: Int
        )] = []
        for (monitorIndex, host) in monitors.enumerated() {
            for edge in [candidate.requestedEdge, candidate.requestedEdge.opposite] {
                let key = ParkingEdgeReservationKey(monitorId: host.id, edge: edge)
                if seen.contains(key) { continue }
                let edgeX = edge == .minimum ? host.frame.minX : host.frame.maxX
                let distance = abs(edgeX - candidate.monitor.frame.midX)
                let edgeRank = edge == candidate.requestedEdge ? 0 : 1
                otherCandidates.append((host, edge, distance, edgeRank, monitorIndex))
            }
        }
        otherCandidates.sort { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.edgeRank != rhs.edgeRank { return lhs.edgeRank < rhs.edgeRank }
            return lhs.monitorOrder < rhs.monitorOrder
        }
        for item in otherCandidates {
            appendIfEligible(item.host, edge: item.edge)
        }

        return ordered
    }

    private static func resolveKeepAliveSlotOrigin(
        for size: CGSize,
        on host: HiddenPlacementMonitorContext,
        edge: AxisHideEdge,
        state: inout EdgeAssignmentState,
        resolver: HiddenWindowPlacementResolver,
        reveal: CGFloat
    ) -> CGPoint? {
        let visible = host.visibleFrame
        guard visible.height >= 1 else { return nil }
        let x = edge == .minimum
            ? host.frame.minX - size.width + reveal
            : host.frame.maxX - reveal

        func spansOverlap(_ lhs: Range<CGFloat>, _ rhs: Range<CGFloat>) -> Bool {
            lhs.lowerBound < rhs.upperBound && rhs.lowerBound < lhs.upperBound
        }

        func canPlace(at y: CGFloat) -> Bool {
            resolver.isZeroCostPlacement(
                for: CGRect(x: x, y: y, width: size.width, height: size.height),
                on: host
            )
        }

        if !state.hasTopCorner {
            let topY = visible.maxY - size.height
            if canPlace(at: topY) {
                state.hasTopCorner = true
                state.placedVerticalSpans.append(topY ..< (topY + size.height))
                return CGPoint(x: x, y: topY)
            }
        }

        if !state.hasBottomCorner {
            let topReserved: CGFloat = state.hasTopCorner ? 1 : 0
            if topReserved + 1 <= visible.height {
                let maxTopAllowed = visible.maxY - topReserved - size.height
                let standardBottomY = min(visible.minY, maxTopAllowed)
                let standardSpan = standardBottomY ..< (standardBottomY + size.height)
                let existingCoversBottomCorner = state.placedVerticalSpans.contains {
                    $0.lowerBound < visible.minY + 1 && $0.upperBound > visible.minY
                }
                if existingCoversBottomCorner,
                   let lowestLowerBound = state.placedVerticalSpans.map(\.lowerBound).min()
                {
                    let nonOverlappingBelowY = min(lowestLowerBound - size.height, maxTopAllowed)
                    if canPlace(at: nonOverlappingBelowY) {
                        state.hasBottomCorner = true
                        state.placedVerticalSpans.append(
                            nonOverlappingBelowY ..< (nonOverlappingBelowY + size.height)
                        )
                        return CGPoint(x: x, y: nonOverlappingBelowY)
                    }
                }
                if canPlace(at: standardBottomY) {
                    state.hasBottomCorner = true
                    state.placedVerticalSpans.append(standardSpan)
                    return CGPoint(x: x, y: standardBottomY)
                }
            }
        }

        // Additional exempt windows sharing an already-occupied edge: prefer non-overlapping
        // vertical spans first, then fall back to an interior span that preserves active corners.
        let topGuard: CGFloat = state.hasTopCorner ? 1 : 0
        let bottomGuard: CGFloat = state.hasBottomCorner ? 1 : 0
        let interiorMinY = visible.minY + bottomGuard
        let interiorMaxY = visible.maxY - topGuard
        let sortedSpans = state.placedVerticalSpans.sorted { $0.lowerBound < $1.lowerBound }

        var gapCursor = interiorMinY
        for span in sortedSpans {
            let gapEnd = min(span.lowerBound, interiorMaxY)
            if gapEnd - gapCursor >= size.height {
                let candidateY = gapEnd - size.height
                let candidateSpan = candidateY ..< (candidateY + size.height)
                if !sortedSpans.contains(where: { spansOverlap($0, candidateSpan) }), canPlace(at: candidateY) {
                    state.placedVerticalSpans.append(candidateSpan)
                    return CGPoint(x: x, y: candidateY)
                }
            }
            gapCursor = max(gapCursor, span.upperBound)
        }
        if interiorMaxY - gapCursor >= size.height {
            let candidateY = interiorMaxY - size.height
            let candidateSpan = candidateY ..< (candidateY + size.height)
            if !sortedSpans.contains(where: { spansOverlap($0, candidateSpan) }), canPlace(at: candidateY) {
                state.placedVerticalSpans.append(candidateSpan)
                return CGPoint(x: x, y: candidateY)
            }
        }

        if let lowestLowerBound = sortedSpans.first?.lowerBound {
            let belowAllY = min(lowestLowerBound - size.height, interiorMaxY - size.height)
            if canPlace(at: belowAllY) {
                state.placedVerticalSpans.append(belowAllY ..< (belowAllY + size.height))
                return CGPoint(x: x, y: belowAllY)
            }
        }

        let fallbackUpper = interiorMaxY - size.height
        let fallbackY = interiorMinY <= fallbackUpper
            ? max(interiorMinY, fallbackUpper)
            : fallbackUpper
        guard canPlace(at: fallbackY) else { return nil }
        state.placedVerticalSpans.append(fallbackY ..< (fallbackY + size.height))
        return CGPoint(x: x, y: fallbackY)
    }
}

struct HiddenWindowPlacementResolver {
    private struct ParkingRequest {
        let size: CGSize
        let requestedEdge: AxisHideEdge
        let reveal: CGFloat
        let orientation: Monitor.Orientation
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
            ? (lower: monitor.frame.minY, upper: monitor.frame.maxY, length: size.height)
            : (lower: monitor.frame.minX, upper: monitor.frame.maxX, length: size.width)
        func isClear(at origin: CGFloat) -> Bool {
            let candidate = edgePlacement(for: request, orthogonalOrigin: origin)
            if candidate.cost < best.cost { best = candidate }
            return best.cost == 0
        }

        let fits = span.length <= span.upper - span.lower
        if fits, isClear(at: min(max(orthogonalOrigin, span.lower), span.upper - span.length)) {
            return best.placement
        }
        if isClear(at: span.lower) { return best.placement }
        if isClear(at: span.upper - span.length) { return best.placement }

        if let outer = outerDisplayPlacement(for: request, fallbackOrigin: best.placement.origin),
           outer.placementCost < best.cost
        {
            return outer
        }
        return best.placement
    }

    private static let keepAliveCornerEncroachmentPenalty: CGFloat = 0.25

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
        var best: (placement: HiddenWindowPlacement, rank: (CGFloat, CGFloat, Int))?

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
                let rank = (encroachment, distance, edge == request.requestedEdge ? 0 : 1)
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

    private func clampedOrthogonalOrigin(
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

    private func edgePlacementCost(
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

    private func keepAliveEncroachmentPenalty(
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
            penalty += Self.keepAliveCornerEncroachmentPenalty
        }
        if top > 0, candidateOrigin.y + size.height > visible.maxY - top {
            penalty += Self.keepAliveCornerEncroachmentPenalty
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

    private func placementCost(for rect: CGRect, on host: HiddenPlacementMonitorContext) -> CGFloat {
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
