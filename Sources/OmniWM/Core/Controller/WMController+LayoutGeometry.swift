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
        let menuBarInset = max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)
        let normalizedTop = normalizedTopStrut(
            top: gaps.outerGapTop,
            menuBarInset: menuBarInset,
            reservedTopInset: bar.top
        )
        var rawStruts = Struts(
            left: gaps.outerGapLeft + bar.left,
            right: gaps.outerGapRight + bar.right,
            top: normalizedTop,
            bottom: gaps.outerGapBottom + bar.bottom
        )
        let clearance = borderClearance(scale: scale)
        let roomed = room.map { roomLayoutStruts($0, base: rawStruts, bar: bar, monitor: monitor, scale: scale) }
        if let roomed { rawStruts = roomed.struts }
        let topKeepAlive = keepAliveClearance.sanitizedTop
        let bottomKeepAlive = keepAliveClearance.sanitizedBottom
        rawStruts.top = max(rawStruts.top, topKeepAlive)
        rawStruts.bottom = max(rawStruts.bottom, bottomKeepAlive)
        let effectiveStruts = Struts(
            left: max(rawStruts.left, borderReservation.left + clearance),
            right: max(rawStruts.right, borderReservation.right + clearance),
            top: max(rawStruts.top, borderReservation.top + clearance, topKeepAlive),
            bottom: max(rawStruts.bottom, borderReservation.bottom + clearance, bottomKeepAlive)
        )
        var roomGapLimits = roomed?.gapLimits ?? [:]
        if topKeepAlive > 0, let topLimit = roomGapLimits[.top] {
            roomGapLimits[.top] = min(topLimit, max(0, effectiveStruts.top - topKeepAlive))
        }
        if bottomKeepAlive > 0, let bottomLimit = roomGapLimits[.bottom] {
            roomGapLimits[.bottom] = min(bottomLimit, max(0, effectiveStruts.bottom - bottomKeepAlive))
        }
        let rawWorkingFrame = computeWorkingArea(parentArea: monitor.visibleFrame, scale: scale, struts: rawStruts)
        let workingFrame = computeWorkingArea(parentArea: monitor.visibleFrame, scale: scale, struts: effectiveStruts)
        let fullscreenLayoutFrame: CGRect
        let borderSafeFillFrame: CGRect
        if gaps.fullscreenUsesOuterGaps {
            fullscreenLayoutFrame = rawWorkingFrame
            borderSafeFillFrame = workingFrame
        } else {
            (fullscreenLayoutFrame, borderSafeFillFrame) = ungappedFullscreenFrames(
                for: monitor, scale: scale, reserved: reserved, borderReservation: borderReservation,
                clearance: clearance, keepAliveClearance: keepAliveClearance
            )
        }
        return MonitorLayoutFrames(
            workingFrame: workingFrame,
            borderSafeFillFrame: borderSafeFillFrame,
            fullscreenLayoutFrame: fullscreenLayoutFrame,
            roomGapLimits: roomGapLimits,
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
            layout: cachedMonitorLayout, gap: cachedInnerGap,
            monitor: (monitorId, monitorRevision), configuration: (revision, runtimeGap),
            keepAliveClearance: keepAliveClearance, usesEdgeGaps: usesEdgeGaps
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

    private static func cachedNiriFocusArea(
        layout: borrowing MonitorLayoutCacheEntry?,
        gap: borrowing InnerGapCacheEntry?,
        monitor: (id: Monitor.ID, revision: UInt64),
        configuration: (revision: UInt64, runtimeGap: Double),
        keepAliveClearance: ParkingEdgeKeepAliveReservation,
        usesEdgeGaps: Bool
    ) -> (area: WorkingAreaContext, gap: CGFloat)? {
        switch layout {
        case .none:
            return nil
        case let .some(layout):
            switch gap {
            case .none:
                return nil
            case let .some(gap):
                guard layout.key.revision == configuration.revision, gap.key.revision == configuration.revision,
                      layout.monitorRevision == monitor.revision, gap.monitorRevision == monitor.revision,
                      layout.key.monitor.id.displayId == monitor.id.displayId,
                      gap.key.monitor.id.displayId == monitor.id.displayId,
                      layout.key.scale == gap.key.scale, gap.key.runtimeGap == configuration.runtimeGap,
                      layout.key.keepAliveClearance == keepAliveClearance
                else { return nil }
                let viewFrame = layout.key.monitor.frame
                let scale = layout.key.scale
                let gapValue = gap.value
                var workingFrame = layout.value.workingFrame
                if !usesEdgeGaps || !layout.value.roomGapLimits.isEmpty {
                    workingFrame = niriWorkingFrame(
                        workingFrame, roomGapLimits: layout.value.roomGapLimits,
                        gap: gapValue, usesEdgeGaps: usesEdgeGaps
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

    private func borderClearance(scale: CGFloat) -> CGFloat {
        BorderConfig.layoutClearance(
            enabled: settings.borders.enabled,
            width: CGFloat(settings.borders.width),
            scale: scale
        )
    }

    func workspaceBarReservedInsets(for monitor: Monitor) -> Struts {
        let bar = workspaceBarBaseReservedInsets(for: monitor)
        guard let room = workspaceBarRoom(for: monitor) else { return bar }
        return roomReservedInsets(room, bar: bar, monitor: monitor)
    }

    private func workspaceBarBaseReservedInsets(for monitor: Monitor) -> Struts {
        let resolved = settings.workspaceBar.resolved(for: monitor)
        return WorkspaceBarGeometry.resolve(
            monitor: monitor,
            resolved: resolved,
            isVisible: isWorkspaceBarConfiguredVisible(on: monitor, resolved: resolved)
        ).reservedInsets
    }

    private func workspaceBarRoom(for monitor: Monitor) -> WorkspaceBarRoom? {
        guard settings.island.enabled, let room = settings.workspaceBar.profileOverride?.room,
              room.includes(monitor), isWorkspaceBarEnabled(
                  on: monitor,
                  resolved: settings.workspaceBar.resolved(for: monitor)
              )
        else { return nil }
        return room
    }

    private func roomValue(_ reservation: WorkspaceBarRoom.Reservation, monitor: Monitor) -> CGFloat {
        let clear: CGFloat = switch reservation.clear {
        case .none: 0
        case .notch: monitor.hasNotch && monitor.notchRange != nil ? monitor.notchHeight : 0
        case .menuBar: max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)
        }
        return reservation.value + clear
    }

    private func roomReservedInsets(_ room: WorkspaceBarRoom, bar: Struts, monitor: Monitor) -> Struts {
        var result = bar
        let inset = max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)
        for (edge, reservation) in room.edges {
            let value = max(0, roomValue(reservation, monitor: monitor) - (edge == .top ? inset : 0))
            switch reservation.mode {
            case .add: result[keyPath: edge.strut] += value
            case .total: result[keyPath: edge.strut] = value
            }
        }
        if let dock = room.dock {
            result[keyPath: dock.edge.strut] = max(
                bar[keyPath: dock.edge.strut], result[keyPath: dock.edge.strut],
                dock.value - (dock.edge == .top ? inset : 0)
            )
        }
        return result
    }

    private func roomLayoutStruts(
        _ room: WorkspaceBarRoom, base: Struts, bar: Struts, monitor: Monitor, scale: CGFloat
    ) -> (struts: Struts, gapLimits: [WorkspaceBarRoom.Edge: CGFloat]) {
        var result = base
        var limits: [WorkspaceBarRoom.Edge: CGFloat] = [:]
        let inset = max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)
        let clearance = borderClearance(scale: scale)
        for (edge, reservation) in room.edges {
            let value = roomValue(reservation, monitor: monitor)
            switch reservation.mode {
            case .add where edge == .top:
                result.top = normalizedTopStrut(
                    top: settings.gaps.resolved(for: monitor).outerGapTop + value,
                    menuBarInset: inset, reservedTopInset: bar.top
                )
            case .add: result[keyPath: edge.strut] += value
            case .total:
                result[keyPath: edge.strut] = max(clearance, value - (edge == .top ? inset : 0))
                limits[edge] = .infinity
            }
        }
        if let dock = room.dock {
            let strut = dock.edge.strut
            let exact = limits[dock.edge] != nil && result[keyPath: strut] >= base[keyPath: strut]
            let floor = max(base[keyPath: strut], result[keyPath: strut])
            let value = dock.value - (dock.edge == .top ? inset : 0)
            result[keyPath: strut] = max(floor, value)
            let gapFloor = max(clearance, floor)
            limits[dock.edge] = exact ? .infinity : value > gapFloor ? value - gapFloor : nil
        }
        return (result, limits)
    }

    private func ungappedFullscreenFrames(
        for monitor: Monitor,
        scale: CGFloat,
        reserved: Struts,
        borderReservation: Struts,
        clearance: CGFloat,
        keepAliveClearance: ParkingEdgeKeepAliveReservation
    ) -> (layout: CGRect, borderSafe: CGRect) {
        var effectiveReserved = reserved
        effectiveReserved.top = max(effectiveReserved.top, keepAliveClearance.sanitizedTop)
        effectiveReserved.bottom = max(effectiveReserved.bottom, keepAliveClearance.sanitizedBottom)
        let layout = computeWorkingArea(
            parentArea: monitor.visibleFrame,
            scale: scale,
            struts: effectiveReserved
        )
        let borderSafe = computeWorkingArea(
            parentArea: monitor.visibleFrame,
            scale: scale,
            struts: Struts(
                left: max(effectiveReserved.left, borderReservation.left + clearance),
                right: max(effectiveReserved.right, borderReservation.right + clearance),
                top: max(effectiveReserved.top, borderReservation.top + clearance),
                bottom: max(effectiveReserved.bottom, borderReservation.bottom + clearance)
            )
        )
        return (layout, borderSafe)
    }
}

extension WorkspaceBarRoom.Edge {
    fileprivate var strut: WritableKeyPath<Struts, CGFloat> {
        switch self {
        case .top: \.top
        case .left: \.left
        case .right: \.right
        case .bottom: \.bottom
        }
    }
}

extension Struts {
    var ipcInsets: IPCInsets {
        IPCInsets(top: Double(top), left: Double(left), bottom: Double(bottom), right: Double(right))
    }
}
