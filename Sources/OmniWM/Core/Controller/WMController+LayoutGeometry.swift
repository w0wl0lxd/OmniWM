// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

extension WMController {
    func innerGap(for monitor: Monitor) -> CGFloat {
        innerGap(for: monitor, scale: backingScaleFactor(for: monitor))
    }

    func innerGap(for monitor: Monitor, scale: CGFloat) -> CGFloat {
        let key = InnerGapCacheEntry.Key(
            monitor: monitor, scale: scale, revision: settings.layoutConfigurationRevision,
            runtimeGap: workspaceManager.gaps
        )
        if let cachedInnerGap, cachedInnerGap.key == key { return cachedInnerGap.value }
        let rawGap = settings.gaps.settings(for: monitor)?.innerGap == nil
            ? CGFloat(workspaceManager.gaps)
            : settings.gaps.resolved(for: monitor).innerGap
        let value = max(rawGap, borderClearance(scale: scale))
        cachedInnerGap = InnerGapCacheEntry(
            key: key, monitorRevision: workspaceManager.monitorRevision, value: value
        )
        return value
    }

    func innerGap(for workspaceId: WorkspaceDescriptor.ID) -> CGFloat {
        guard let monitor = workspaceManager.monitor(for: workspaceId) else {
            return CGFloat(workspaceManager.gaps)
        }
        return innerGap(for: monitor)
    }

    func resolvedDwindleSettings(for monitor: Monitor) -> ResolvedDwindleSettings {
        resolvedDwindleSettings(for: monitor, scale: backingScaleFactor(for: monitor))
    }

    func resolvedDwindleSettings(for monitor: Monitor, scale: CGFloat) -> ResolvedDwindleSettings {
        let resolved = settings.dwindle.resolved(for: monitor)
        return ResolvedDwindleSettings(
            smartSplit: resolved.smartSplit,
            defaultSplitRatio: resolved.defaultSplitRatio,
            splitWidthMultiplier: resolved.splitWidthMultiplier,
            singleWindowFit: resolved.singleWindowFit,
            useGlobalGaps: resolved.useGlobalGaps,
            innerGap: max(resolved.innerGap, borderClearance(scale: scale))
        )
    }

    func keepAliveLayoutClearance(for monitor: Monitor) -> ParkingEdgeKeepAliveReservation {
        guard workspaceManager.hasParkingOcclusionExemptWindows else {
            return .zero
        }
        guard workspaceManager.spaceTopology.isDisplayShowingFullscreenSpace(on: monitor) != true else {
            return .zero
        }
        return layoutRefreshController.currentKeepAliveParkingPlan().monitorClearance(for: monitor.id)
    }

    func keepAliveLayoutClearance(
        for monitor: Monitor,
        using plan: borrowing KeepAliveParkingPlan
    ) -> ParkingEdgeKeepAliveReservation {
        guard !plan.reservationsByEdge.isEmpty else {
            return .zero
        }
        guard workspaceManager.spaceTopology.isDisplayShowingFullscreenSpace(on: monitor) != true else {
            return .zero
        }
        return plan.monitorClearance(for: monitor.id)
    }

    func seedKeepAliveLayoutClearanceIfNeeded(for monitor: Monitor) {
        guard workspaceManager.hasParkingOcclusionExemptWindows || !lastKeepAliveClearanceByMonitor.isEmpty else {
            return
        }
        guard lastKeepAliveClearanceByMonitor[monitor.id] == nil else { return }
        let clearance = keepAliveLayoutClearance(for: monitor)
        if !clearance.isEmpty {
            lastKeepAliveClearanceByMonitor[monitor.id] = clearance
        }
    }

    @discardableResult
    func reconcileKeepAliveLayoutClearance(
        using plan: borrowing KeepAliveParkingPlan,
        requestRelayoutIfNeeded: Bool = true
    ) -> Set<WorkspaceDescriptor.ID> {
        guard !plan.reservationsByEdge.isEmpty || !lastKeepAliveClearanceByMonitor.isEmpty else {
            return []
        }
        var affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        var activeMonitorIds: Set<Monitor.ID> = []
        activeMonitorIds.reserveCapacity(workspaceManager.monitors.count)

        for monitor in workspaceManager.monitors {
            activeMonitorIds.insert(monitor.id)
            let current = keepAliveLayoutClearance(for: monitor, using: plan)
            let previous = lastKeepAliveClearanceByMonitor[monitor.id] ?? .zero
            if current != previous {
                if current.isEmpty {
                    lastKeepAliveClearanceByMonitor.removeValue(forKey: monitor.id)
                } else {
                    lastKeepAliveClearanceByMonitor[monitor.id] = current
                }
                if let activeWorkspace = workspaceManager.activeWorkspaceOrFirst(on: monitor.id) {
                    affectedWorkspaceIds.insert(activeWorkspace.id)
                }
            } else if current.isEmpty {
                lastKeepAliveClearanceByMonitor.removeValue(forKey: monitor.id)
            }
        }
        if lastKeepAliveClearanceByMonitor.keys.contains(where: { !activeMonitorIds.contains($0) }) {
            lastKeepAliveClearanceByMonitor = lastKeepAliveClearanceByMonitor.filter {
                activeMonitorIds.contains($0.key)
            }
        }
        if requestRelayoutIfNeeded, !affectedWorkspaceIds.isEmpty {
            layoutRefreshController.requestRelayout(
                reason: .layoutConfigChanged,
                affectedWorkspaceIds: affectedWorkspaceIds
            )
        }
        return affectedWorkspaceIds
    }

    func layoutFrames(
        for monitor: Monitor,
        scale: CGFloat
    ) -> MonitorLayoutFrames {
        let keepAliveClearance = keepAliveLayoutClearance(for: monitor)
        let key = MonitorLayoutCacheEntry.Key(
            monitor: monitor,
            scale: scale,
            revision: settings.layoutConfigurationRevision,
            keepAliveClearance: keepAliveClearance
        )
        if let cachedMonitorLayout, cachedMonitorLayout.key == key { return cachedMonitorLayout.value }
        let value = buildLayoutFrames(for: monitor, scale: scale, keepAliveClearance: keepAliveClearance)
        cachedMonitorLayout = MonitorLayoutCacheEntry(
            key: key, monitorRevision: workspaceManager.monitorRevision, value: value
        )
        return value
    }

    private struct UngappedFullscreenInsets {
        let reserved: Struts
        let borderReservation: Struts
        let clearance: CGFloat
        let keepAliveClearance: ParkingEdgeKeepAliveReservation
    }

    private struct NiriFocusAreaCacheQuery {
        let monitorId: Monitor.ID
        let monitorRevision: UInt64
        let revision: UInt64
        let runtimeGap: Double
        let keepAliveClearance: ParkingEdgeKeepAliveReservation
        let usesEdgeGaps: Bool
    }

    private func buildLayoutFrames(
        for monitor: Monitor,
        scale: CGFloat,
        keepAliveClearance: ParkingEdgeKeepAliveReservation
    ) -> MonitorLayoutFrames {
        let bar = workspaceBarBaseReservedInsets(for: monitor)
        let room = workspaceBarRoom(for: monitor)
        let reserved = room.map { roomReservedInsets($0, bar: bar, monitor: monitor) } ?? bar
        var borderReservation = bar
        for (edge, reservation) in room?.edges ?? [:] where reservation.mode == .total {
            borderReservation[keyPath: edge.strut] = 0
        }
        let gaps = settings.gaps.resolved(for: monitor)
        let clearance = borderClearance(scale: scale)
        let struts = resolveLayoutStruts(
            for: monitor,
            room: room,
            input: LayoutStrutsInput(
                scale: scale,
                bar: bar,
                borderReservation: borderReservation,
                gaps: gaps,
                clearance: clearance,
                keepAliveClearance: keepAliveClearance
            )
        )
        let rawWorkingFrame = computeWorkingArea(parentArea: monitor.visibleFrame, scale: scale, struts: struts.raw)
        let workingFrame = computeWorkingArea(parentArea: monitor.visibleFrame, scale: scale, struts: struts.effective)
        let fullscreenLayoutFrame: CGRect
        let borderSafeFillFrame: CGRect
        if gaps.fullscreenUsesOuterGaps {
            fullscreenLayoutFrame = rawWorkingFrame
            borderSafeFillFrame = workingFrame
        } else {
            (fullscreenLayoutFrame, borderSafeFillFrame) = ungappedFullscreenFrames(
                for: monitor,
                scale: scale,
                insets: UngappedFullscreenInsets(
                    reserved: reserved,
                    borderReservation: borderReservation,
                    clearance: clearance,
                    keepAliveClearance: keepAliveClearance
                )
            )
        }
        return MonitorLayoutFrames(
            workingFrame: workingFrame,
            borderSafeFillFrame: borderSafeFillFrame,
            fullscreenLayoutFrame: fullscreenLayoutFrame,
            roomGapLimits: struts.roomGapLimits,
            fullscreenUsesOuterGaps: gaps.fullscreenUsesOuterGaps
        )
    }

    func niriInteractionGeometry(
        for monitor: Monitor
    ) -> NiriInteractionGeometry {
        niriInteractionGeometry(for: monitor, scale: backingScaleFactor(for: monitor))
    }

    func niriInteractionGeometry(
        for monitor: Monitor,
        scale: CGFloat
    ) -> NiriInteractionGeometry {
        let gap = innerGap(for: monitor, scale: scale)
        let frames = layoutFrames(for: monitor, scale: scale)
        let workingFrame = niriWorkingFrame(frames.workingFrame, roomGapLimits: frames.roomGapLimits, gap: gap)
        let fullscreenLayoutFrame = frames.fullscreenUsesOuterGaps
            ? workingFrame.insetBy(dx: gap, dy: gap)
            : frames.fullscreenLayoutFrame
        let workingArea = WorkingAreaContext(
            workingFrame: workingFrame,
            singleWindowFrame: frames.workingFrame,
            borderSafeFillFrame: frames.borderSafeFillFrame,
            fullscreenLayoutFrame: fullscreenLayoutFrame,
            viewFrame: monitor.frame,
            scale: scale
        )
        return NiriInteractionGeometry(
            workingFrame: workingFrame,
            innerGap: gap,
            scale: scale,
            workingArea: workingArea
        )
    }

    func settledKeyboardFocusFrame(for entry: borrowing WindowState) -> CGRect? {
        let workspaceId = entry.workspaceId
        guard entry.layoutReason == .standard,
              workspaceManager.activeLayoutKind(for: workspaceId) == .niri,
              let monitorId = workspaceManager.monitorIdShowingWorkspace(workspaceId),
              !workspaceManager.animationDriver.hasInteractiveViewportMotion(in: workspaceId),
              let geometry = niriFocusArea(on: monitorId)
        else { return nil }
        let state = workspaceManager.niriViewportState(for: workspaceId)
        guard let engine = niriEngine,
              let orientation = engine.monitors[monitorId]?.orientation
        else { return nil }
        return engine.settledKeyboardFocusFrame(
            for: entry.token,
            selection: NiriViewportSelection(state: state, workspaceId: workspaceId),
            area: geometry.area, gap: geometry.gap, orientation: orientation
        )
    }

    private func niriFocusArea(on monitorId: Monitor.ID) -> (area: WorkingAreaContext, gap: CGFloat)? {
        let monitorRevision = workspaceManager.monitorRevision
        let revision = settings.layoutConfigurationRevision
        let runtimeGap = workspaceManager.gaps
        let usesEdgeGaps = settings.niri.layoutUsesEdgeGaps
        let keepAliveClearance = workspaceManager.monitor(byId: monitorId).map {
            keepAliveLayoutClearance(for: $0)
        } ?? .zero
        if let cached = Self.cachedNiriFocusArea(
            layout: cachedMonitorLayout,
            gap: cachedInnerGap,
            query: NiriFocusAreaCacheQuery(
                monitorId: monitorId,
                monitorRevision: monitorRevision,
                revision: revision,
                runtimeGap: runtimeGap,
                keepAliveClearance: keepAliveClearance,
                usesEdgeGaps: usesEdgeGaps
            )
        ) {
            return cached
        }
        guard let monitor = workspaceManager.monitor(byId: monitorId) else { return nil }
        let geometry = niriInteractionGeometry(for: monitor)
        let area = WorkingAreaContext(
            workingFrame: geometry.workingFrame, viewFrame: monitor.frame, scale: geometry.scale
        )
        return (area, geometry.innerGap)
    }

    @inline(__always)
    private static func cachedNiriFocusArea(
        layout: borrowing MonitorLayoutCacheEntry?,
        gap: borrowing InnerGapCacheEntry?,
        query: NiriFocusAreaCacheQuery
    ) -> (area: WorkingAreaContext, gap: CGFloat)? {
        switch layout {
        case .none:
            return nil
        case let .some(layout):
            switch gap {
            case .none:
                return nil
            case let .some(gap):
                guard layout.key.revision == query.revision, gap.key.revision == query.revision,
                      layout.monitorRevision == query.monitorRevision, gap.monitorRevision == query.monitorRevision,
                      layout.key.monitor.id.displayId == query.monitorId.displayId,
                      gap.key.monitor.id.displayId == query.monitorId.displayId,
                      layout.key.scale == gap.key.scale, gap.key.runtimeGap == query.runtimeGap,
                      layout.key.keepAliveClearance == query.keepAliveClearance
                else { return nil }
                let viewFrame = layout.key.monitor.frame
                let scale = layout.key.scale
                let gapValue = gap.value
                var workingFrame = layout.value.workingFrame
                if !query.usesEdgeGaps || !layout.value.roomGapLimits.isEmpty {
                    workingFrame = niriWorkingFrame(
                        workingFrame, roomGapLimits: layout.value.roomGapLimits,
                        gap: gapValue, usesEdgeGaps: query.usesEdgeGaps
                    )
                }
                return (WorkingAreaContext(workingFrame: workingFrame, viewFrame: viewFrame, scale: scale), gapValue)
            }
        }
    }

    func insetWorkingFrame(for monitor: Monitor) -> CGRect {
        let scale = backingScaleFactor(for: monitor)
        return layoutFrames(for: monitor, scale: scale).workingFrame
    }

    func computeMonitorWorkingFrame(for monitor: borrowing Monitor) -> CGRect {
        let keepAliveClearance = keepAliveLayoutClearance(for: monitor)
        return buildLayoutFrames(
            for: monitor,
            scale: monitor.backingScale,
            keepAliveClearance: keepAliveClearance
        ).workingFrame
    }

    func niriWorkingFrame(for monitor: Monitor) -> CGRect {
        let scale = backingScaleFactor(for: monitor)
        let frames = layoutFrames(for: monitor, scale: scale)
        return niriWorkingFrame(
            frames.workingFrame, roomGapLimits: frames.roomGapLimits, gap: innerGap(for: monitor, scale: scale)
        )
    }

    func niriWorkingFrame(
        _ workingFrame: CGRect, roomGapLimits: [WorkspaceBarRoom.Edge: CGFloat], gap: CGFloat
    ) -> CGRect {
        Self.niriWorkingFrame(
            workingFrame,
            roomGapLimits: roomGapLimits,
            gap: gap,
            usesEdgeGaps: settings.niri.edgeGaps
        )
    }

    @inline(__always)
    private static func niriWorkingFrame(
        _ workingFrame: CGRect,
        roomGapLimits: borrowing [WorkspaceBarRoom.Edge: CGFloat],
        gap: CGFloat,
        usesEdgeGaps: Bool
    ) -> CGRect {
        guard usesEdgeGaps else { return workingFrame.insetBy(dx: -gap, dy: -gap) }
        var frame = workingFrame
        var index = roomGapLimits.startIndex
        while index != roomGapLimits.endIndex {
            let (edge, limit) = roomGapLimits[index]
            roomGapLimits.formIndex(after: &index)
            let outset = min(gap, limit)
            switch edge {
            case .left:
                frame.origin.x -= outset
                frame.size.width += outset
            case .right: frame.size.width += outset
            case .bottom:
                frame.origin.y -= outset
                frame.size.height += outset
            case .top: frame.size.height += outset
            }
        }
        return frame
    }

    func niriFullscreenLayoutFrame(
        _ fullscreenLayoutFrame: CGRect,
        workingFrame: CGRect,
        roomGapLimits: [WorkspaceBarRoom.Edge: CGFloat],
        monitor: Monitor,
        gap: CGFloat
    ) -> CGRect {
        guard settings.gaps.resolvedFullscreenUsesOuterGaps(for: monitor) else { return fullscreenLayoutFrame }
        return niriWorkingFrame(workingFrame, roomGapLimits: roomGapLimits, gap: gap).insetBy(dx: gap, dy: gap)
    }

    func fullscreenLayoutFrame(for monitor: Monitor) -> CGRect {
        let scale = backingScaleFactor(for: monitor)
        return layoutFrames(for: monitor, scale: scale).fullscreenLayoutFrame
    }

    func borderSafeFillFrame(for monitor: Monitor) -> CGRect {
        let scale = backingScaleFactor(for: monitor)
        return layoutFrames(for: monitor, scale: scale).borderSafeFillFrame
    }

    func backingScaleFactor(for monitor: Monitor) -> CGFloat {
        layoutRefreshController.backingScale(for: monitor)
    }

    func borderClearance(scale: CGFloat) -> CGFloat {
        BorderConfig.layoutClearance(
            enabled: settings.borders.enabled,
            width: CGFloat(settings.borders.width),
            scale: scale
        )
    }

    private func ungappedFullscreenFrames(
        for monitor: Monitor,
        scale: CGFloat,
        insets: UngappedFullscreenInsets
    ) -> (layout: CGRect, borderSafe: CGRect) {
        var effectiveReserved = insets.reserved
        effectiveReserved.top = max(effectiveReserved.top, insets.keepAliveClearance.sanitizedTop)
        effectiveReserved.bottom = max(effectiveReserved.bottom, insets.keepAliveClearance.sanitizedBottom)
        let layout = computeWorkingArea(
            parentArea: monitor.visibleFrame,
            scale: scale,
            struts: effectiveReserved
        )
        let borderSafe = computeWorkingArea(
            parentArea: monitor.visibleFrame,
            scale: scale,
            struts: Struts(
                left: max(effectiveReserved.left, insets.borderReservation.left + insets.clearance),
                right: max(effectiveReserved.right, insets.borderReservation.right + insets.clearance),
                top: max(effectiveReserved.top, insets.borderReservation.top + insets.clearance),
                bottom: max(effectiveReserved.bottom, insets.borderReservation.bottom + insets.clearance)
            )
        )
        return (layout, borderSafe)
    }
}
