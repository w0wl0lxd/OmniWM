// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

extension WMController {
    struct ResolvedLayoutStruts {
        let raw: Struts
        let effective: Struts
        let roomGapLimits: [WorkspaceBarRoom.Edge: CGFloat]
    }

    struct LayoutStrutsInput {
        let scale: CGFloat
        let bar: Struts
        let borderReservation: Struts
        let gaps: ResolvedGapSettings
        let clearance: CGFloat
        let keepAliveClearance: ParkingEdgeKeepAliveReservation
    }

    @inline(__always)
    func resolveLayoutStruts(
        for monitor: Monitor,
        room: borrowing WorkspaceBarRoom?,
        input: LayoutStrutsInput
    ) -> ResolvedLayoutStruts {
        let menuBarInset = max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)
        let normalizedTop = normalizedTopStrut(
            top: input.gaps.outerGapTop,
            menuBarInset: menuBarInset,
            reservedTopInset: input.bar.top
        )
        var rawStruts = Struts(
            left: input.gaps.outerGapLeft + input.bar.left,
            right: input.gaps.outerGapRight + input.bar.right,
            top: normalizedTop,
            bottom: input.gaps.outerGapBottom + input.bar.bottom
        )
        let roomed: (struts: Struts, gapLimits: [WorkspaceBarRoom.Edge: CGFloat])? = switch room {
        case .none:
            nil
        case let .some(room):
            roomLayoutStruts(room, base: rawStruts, bar: input.bar, monitor: monitor, scale: input.scale)
        }
        if let roomed { rawStruts = roomed.struts }
        let topKeepAlive = input.keepAliveClearance.sanitizedTop
        let bottomKeepAlive = input.keepAliveClearance.sanitizedBottom
        rawStruts.top = max(rawStruts.top, topKeepAlive)
        rawStruts.bottom = max(rawStruts.bottom, bottomKeepAlive)
        let effectiveStruts = Struts(
            left: max(rawStruts.left, input.borderReservation.left + input.clearance),
            right: max(rawStruts.right, input.borderReservation.right + input.clearance),
            top: max(rawStruts.top, input.borderReservation.top + input.clearance, topKeepAlive),
            bottom: max(rawStruts.bottom, input.borderReservation.bottom + input.clearance, bottomKeepAlive)
        )
        var roomGapLimits = roomed?.gapLimits ?? [:]
        if topKeepAlive > 0, let topLimit = roomGapLimits[.top] {
            roomGapLimits[.top] = min(topLimit, max(0, effectiveStruts.top - topKeepAlive))
        }
        if bottomKeepAlive > 0, let bottomLimit = roomGapLimits[.bottom] {
            roomGapLimits[.bottom] = min(bottomLimit, max(0, effectiveStruts.bottom - bottomKeepAlive))
        }
        return ResolvedLayoutStruts(raw: rawStruts, effective: effectiveStruts, roomGapLimits: roomGapLimits)
    }

    func workspaceBarReservedInsets(for monitor: Monitor) -> Struts {
        let bar = workspaceBarBaseReservedInsets(for: monitor)
        guard let room = workspaceBarRoom(for: monitor) else { return bar }
        return roomReservedInsets(room, bar: bar, monitor: monitor)
    }

    func workspaceBarBaseReservedInsets(for monitor: Monitor) -> Struts {
        let resolved = settings.workspaceBar.resolved(for: monitor)
        return WorkspaceBarGeometry.resolve(
            monitor: monitor,
            resolved: resolved,
            isVisible: isWorkspaceBarConfiguredVisible(on: monitor, resolved: resolved)
        ).reservedInsets
    }

    func workspaceBarRoom(for monitor: Monitor) -> WorkspaceBarRoom? {
        guard settings.island.enabled, let room = settings.workspaceBar.profileOverride?.room,
              room.includes(monitor), isWorkspaceBarEnabled(
                  on: monitor,
                  resolved: settings.workspaceBar.resolved(for: monitor)
              )
        else { return nil }
        return room
    }

    func roomReservedInsets(_ room: WorkspaceBarRoom, bar: Struts, monitor: Monitor) -> Struts {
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

    func roomLayoutStruts(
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

    private func roomValue(_ reservation: WorkspaceBarRoom.Reservation, monitor: Monitor) -> CGFloat {
        let clear: CGFloat = switch reservation.clear {
        case .none: 0
        case .notch: monitor.hasNotch && monitor.notchRange != nil ? monitor.notchHeight : 0
        case .menuBar: max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)
        }
        return reservation.value + clear
    }
}

extension WorkspaceBarRoom.Edge {
    var strut: WritableKeyPath<Struts, CGFloat> {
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
