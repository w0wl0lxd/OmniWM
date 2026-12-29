// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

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
        var planResolver = KeepAlivePlanResolver(
            monitors: monitors,
            obstacles: obstacles,
            baseReveal: baseReveal
        )
        return planResolver.resolve(candidates: candidates)
    }
}

struct KeepAliveHostEdge {
    let host: HiddenPlacementMonitorContext
    let edge: AxisHideEdge
}

private struct RankedZeroCostEdge {
    let hostEdge: KeepAliveHostEdge
    let distance: CGFloat
    let edgeRank: Int
    let monitorOrder: Int
}

struct KeepAliveEdgeAssignmentState {
    var hasTopCorner = false
    var hasBottomCorner = false
    var placedVerticalSpans: [Range<CGFloat>] = []

    var isEmpty: Bool {
        placedVerticalSpans.isEmpty
    }

    var count: Int {
        placedVerticalSpans.count
    }
}

private struct KeepAlivePlanResolver {
    let monitors: [HiddenPlacementMonitorContext]
    let monitorsById: [Monitor.ID: HiddenPlacementMonitorContext]
    let obstacles: [ExternalDisplayBounds]
    let baseReveal: CGFloat
    let reveal: CGFloat
    var plan = KeepAliveParkingPlan()
    var edgeStates: [ParkingEdgeReservationKey: KeepAliveEdgeAssignmentState] = [:]

    init(
        monitors: [HiddenPlacementMonitorContext],
        obstacles: [ExternalDisplayBounds],
        baseReveal: CGFloat
    ) {
        self.monitors = monitors
        var byId: [Monitor.ID: HiddenPlacementMonitorContext] = [:]
        byId.reserveCapacity(monitors.count)
        for context in monitors {
            byId[context.id] = context
        }
        monitorsById = byId
        self.obstacles = obstacles
        self.baseReveal = baseReveal
        reveal = HiddenWindowPlacementResolver.effectiveReveal(baseReveal: baseReveal)
    }

    mutating func resolve(candidates: [KeepAliveParkingCandidate]) -> KeepAliveParkingPlan {
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.admission != rhs.admission { return lhs.admission < rhs.admission }
            if lhs.token.windowId != rhs.token.windowId { return lhs.token.windowId < rhs.token.windowId }
            return lhs.token.pid < rhs.token.pid
        }
        for candidate in sorted {
            resolveCandidate(candidate)
        }
        return plan
    }

    private mutating func resolveCandidate(_ candidate: KeepAliveParkingCandidate) {
        guard candidate.size.width.isFinite, candidate.size.height.isFinite,
              candidate.size.width > 0, candidate.size.height > 0
        else {
            return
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
        let candidateEdges = orderedZeroCostEdges(for: candidate, base: base, resolver: resolver)
        guard !candidateEdges.isEmpty else {
            plan.placementsByToken[candidate.token] = base
            return
        }
        let balancedEdges = prioritizeCandidateEdges(candidateEdges, ownMonitorId: candidate.monitor.id)
        plan.placementsByToken[candidate.token] = assignSlot(
            for: candidate,
            in: balancedEdges,
            resolver: resolver
        ) ?? base
    }

    private func prioritizeCandidateEdges(
        _ candidateEdges: [KeepAliveHostEdge],
        ownMonitorId: Monitor.ID
    ) -> [KeepAliveHostEdge] {
        // Keep exempt windows on their own monitor's zero-cost outer edges first (balancing
        // across empty own-monitor outer edges before using a bottom corner on the same edge),
        // and only spill onto other monitors' outer edges when the own monitor has no zero-cost
        // edge or every own-monitor corner slot is full.
        let ownMonitorEdges = candidateEdges.filter { $0.host.id == ownMonitorId }
        let externalMonitorEdges = candidateEdges.filter { $0.host.id != ownMonitorId }

        let ownEmptyEdges = ownMonitorEdges.filter {
            let key = ParkingEdgeReservationKey(monitorId: $0.host.id, edge: $0.edge)
            return edgeStates[key]?.isEmpty ?? true
        }
        let ownFreeCornerEdges = ownMonitorEdges.filter {
            let key = ParkingEdgeReservationKey(monitorId: $0.host.id, edge: $0.edge)
            guard let state = edgeStates[key] else { return false }
            return !state.isEmpty && (!state.hasTopCorner || !state.hasBottomCorner)
        }
        let ownOverflowEdges = ownMonitorEdges.filter {
            let key = ParkingEdgeReservationKey(monitorId: $0.host.id, edge: $0.edge)
            guard let state = edgeStates[key] else { return false }
            return state.hasTopCorner && state.hasBottomCorner
        }
        return ownEmptyEdges
            + balancedByLoad(ownFreeCornerEdges)
            + balancedByLoad(externalMonitorEdges)
            + balancedByLoad(ownOverflowEdges)
    }

    private func balancedByLoad(_ edges: [KeepAliveHostEdge]) -> [KeepAliveHostEdge] {
        edges.enumerated().sorted { lhs, rhs in
            let lhsKey = ParkingEdgeReservationKey(monitorId: lhs.element.host.id, edge: lhs.element.edge)
            let rhsKey = ParkingEdgeReservationKey(monitorId: rhs.element.host.id, edge: rhs.element.edge)
            let lhsCount = edgeStates[lhsKey]?.count ?? 0
            let rhsCount = edgeStates[rhsKey]?.count ?? 0
            if lhsCount != rhsCount { return lhsCount < rhsCount }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private mutating func assignSlot(
        for candidate: KeepAliveParkingCandidate,
        in balancedEdges: [KeepAliveHostEdge],
        resolver: HiddenWindowPlacementResolver
    ) -> HiddenWindowPlacement? {
        for target in balancedEdges {
            let edgeKey = ParkingEdgeReservationKey(monitorId: target.host.id, edge: target.edge)
            var state = edgeStates[edgeKey] ?? KeepAliveEdgeAssignmentState()
            guard let slotOrigin = KeepAliveSlotContext.resolveOrigin(
                size: candidate.size,
                target: target,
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
            return HiddenWindowPlacement(
                requestedEdge: candidate.requestedEdge,
                resolvedEdge: target.edge,
                origin: slotOrigin,
                hostMonitorId: target.host.id,
                placementCost: 0
            )
        }
        return nil
    }

    private func orderedZeroCostEdges(
        for candidate: KeepAliveParkingCandidate,
        base: HiddenWindowPlacement,
        resolver: HiddenWindowPlacementResolver
    ) -> [KeepAliveHostEdge] {
        var ordered: [KeepAliveHostEdge] = []
        var seen: Set<ParkingEdgeReservationKey> = []

        if base.placementCost == 0, let baseHost = monitorsById[base.hostMonitorId] {
            appendEligibleZeroCostEdge(
                KeepAliveHostEdge(host: baseHost, edge: base.resolvedEdge),
                candidateSize: candidate.size,
                resolver: resolver,
                seen: &seen,
                into: &ordered
            )
            appendEligibleZeroCostEdge(
                KeepAliveHostEdge(host: baseHost, edge: base.resolvedEdge.opposite),
                candidateSize: candidate.size,
                resolver: resolver,
                seen: &seen,
                into: &ordered
            )
        }

        for item in rankedRemainingZeroCostEdges(for: candidate, excluding: seen) {
            appendEligibleZeroCostEdge(
                item.hostEdge,
                candidateSize: candidate.size,
                resolver: resolver,
                seen: &seen,
                into: &ordered
            )
        }
        return ordered
    }

    private func rankedRemainingZeroCostEdges(
        for candidate: KeepAliveParkingCandidate,
        excluding seen: Set<ParkingEdgeReservationKey>
    ) -> [RankedZeroCostEdge] {
        var otherCandidates: [RankedZeroCostEdge] = []
        for (monitorIndex, host) in monitors.enumerated() {
            for edge in [candidate.requestedEdge, candidate.requestedEdge.opposite] {
                let key = ParkingEdgeReservationKey(monitorId: host.id, edge: edge)
                if seen.contains(key) { continue }
                let edgeX = edge == .minimum ? host.frame.minX : host.frame.maxX
                let distance = abs(edgeX - candidate.monitor.frame.midX)
                let edgeRank = edge == candidate.requestedEdge ? 0 : 1
                otherCandidates.append(
                    RankedZeroCostEdge(
                        hostEdge: KeepAliveHostEdge(host: host, edge: edge),
                        distance: distance,
                        edgeRank: edgeRank,
                        monitorOrder: monitorIndex
                    )
                )
            }
        }
        otherCandidates.sort { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.edgeRank != rhs.edgeRank { return lhs.edgeRank < rhs.edgeRank }
            return lhs.monitorOrder < rhs.monitorOrder
        }
        return otherCandidates
    }

    private func appendEligibleZeroCostEdge(
        _ hostEdge: KeepAliveHostEdge,
        candidateSize: CGSize,
        resolver: HiddenWindowPlacementResolver,
        seen: inout Set<ParkingEdgeReservationKey>,
        into ordered: inout [KeepAliveHostEdge]
    ) {
        let host = hostEdge.host
        let edge = hostEdge.edge
        guard !host.visibleFrame.isNull, !host.visibleFrame.isInfinite,
              host.visibleFrame.size.hasFinitePositiveDimensions()
        else {
            return
        }
        let key = ParkingEdgeReservationKey(monitorId: host.id, edge: edge)
        guard seen.insert(key).inserted else { return }
        let x = edge == .minimum
            ? host.frame.minX - candidateSize.width + reveal
            : host.frame.maxX - reveal
        let topRect = CGRect(
            x: x,
            y: host.visibleFrame.maxY - candidateSize.height,
            width: candidateSize.width,
            height: candidateSize.height
        )
        let bottomRect = CGRect(
            x: x,
            y: min(host.visibleFrame.minY, host.visibleFrame.maxY - 1 - candidateSize.height),
            width: candidateSize.width,
            height: candidateSize.height
        )
        guard resolver.isZeroCostPlacement(for: topRect, on: host)
            || resolver.isZeroCostPlacement(for: bottomRect, on: host)
        else {
            return
        }
        ordered.append(hostEdge)
    }
}
