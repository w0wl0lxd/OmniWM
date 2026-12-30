// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension WorldView {
    func parkingEdgeMasks() -> [DesiredParkingEdgeMask] {
        guard !controller.settings.focus.parkingEdgeMasksEnabledUntracked else { return navigableParkingEdgeMasks() }
        guard controller.settings.focus.edgeNavigationEnabledUntracked else { return [] }
        var masks = navigableParkingEdgeMasks()
        var kept = 0
        for index in masks.indices where masks[index].navigation != nil {
            masks.swapAt(kept, index)
            masks[kept].drawsMask = false
            masks[kept].firstKeepAliveCapFrame = nil
            masks[kept].secondKeepAliveCapFrame = nil
            kept += 1
        }
        masks.removeSubrange(kept...)
        return masks
    }

    private func navigableParkingEdgeMasks() -> [DesiredParkingEdgeMask] {
        let keepAliveReservations: [ParkingEdgeMaskKey: ParkingEdgeKeepAliveReservation]? =
            controller.workspaceManager.hasParkingOcclusionExemptWindows
                ? controller.layoutRefreshController.currentKeepAliveParkingPlan().maskReservations()
                : nil
        var masks = SurfaceDerivation.deriveParkingEdgeMasks(
            monitors: monitors,
            spaceTopology: spaceTopology,
            keepAliveReservations: keepAliveReservations
        )
        guard controller.isEnabled, !controller.isOverviewOpen(),
              !controller.mouseEventHandler.isInputSuppressed,
              let engine = controller.niriEngine
        else { return masks }

        let navigationEnabled = controller.settings.focus.edgeNavigationEnabledUntracked
        for monitor in monitors {
            applyMonitorParkingEdgeNavigation(
                on: monitor,
                navigationEnabled: navigationEnabled,
                engine: engine,
                keepAliveReservations: keepAliveReservations,
                masks: &masks
            )
        }
        return masks
    }

    private func applyMonitorParkingEdgeNavigation(
        on monitor: borrowing Monitor,
        navigationEnabled: Bool,
        engine: NiriLayoutEngine,
        keepAliveReservations: [ParkingEdgeMaskKey: ParkingEdgeKeepAliveReservation]?,
        masks: inout [DesiredParkingEdgeMask]
    ) {
        let monitorId = monitor.id
        guard masks.contains(where: { $0.key.monitorId == monitorId }),
              let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId),
              controller.workspaceManager.activeLayoutKind(for: workspace.id) == .niri,
              !hasPendingNativeFullscreenTransition(in: workspace.id)
        else { return }
        if !navigationEnabled {
            guard engine.hasProjectedColumns(in: workspace.id),
                  controller.settings.monitors.effectiveOrientation(for: monitor) == .vertical
            else { return }
            Self.setParkingEdgeMask(
                .bottom, on: monitor, navigation: nil, keepAliveReservations: keepAliveReservations, masks: &masks
            )
            Self.setParkingEdgeMask(
                .top, on: monitor, navigation: nil, keepAliveReservations: keepAliveReservations, masks: &masks
            )
            return
        }
        let columns = engine.projectedColumns(in: workspace.id)
        guard !columns.isEmpty else { return }
        let state = controller.workspaceManager.niriViewportState(for: workspace.id)
        let activeIndex = engine.projectedActiveColumnIndex(state: state, columns: columns, in: workspace.id)
        let orientation = controller.settings.monitors.effectiveOrientation(for: monitor)
        let firstSide: ParkingEdgeMaskKey.Side = orientation == .horizontal ? .left : .bottom
        let secondSide: ParkingEdgeMaskKey.Side = orientation == .horizontal ? .right : .top
        let sides: InlineArray<2, ParkingEdgeMaskKey.Side> = [firstSide, secondSide]
        for slot in sides.indices {
            let side = sides[slot]
            let targetIndex = activeIndex + side.step
            let navigation: ParkingEdgeNavigation? = if columns.indices.contains(targetIndex),
                                                        let window = engine
                                                            .projectedActiveWindow(in: columns[targetIndex])
            {
                ParkingEdgeNavigation(
                    workspaceId: workspace.id,
                    target: window.token,
                    hoverEnabled: controller.focusFollowsMouseEnabled
                )
            } else {
                nil
            }
            Self.setParkingEdgeMask(
                side, on: monitor, navigation: navigation, keepAliveReservations: keepAliveReservations, masks: &masks
            )
        }
    }

    private static func setParkingEdgeMask(
        _ side: ParkingEdgeMaskKey.Side,
        on monitor: borrowing Monitor,
        navigation: ParkingEdgeNavigation?,
        keepAliveReservations: [ParkingEdgeMaskKey: ParkingEdgeKeepAliveReservation]?,
        masks: inout [DesiredParkingEdgeMask]
    ) {
        let key = ParkingEdgeMaskKey(monitorId: monitor.id, side: side)
        if let index = masks.firstIndex(where: { $0.key == key }) {
            masks[index].navigation = navigation
        } else {
            var frame = side.frame(in: monitor.visibleFrame)
            if let keepAliveReservations, !keepAliveReservations.isEmpty {
                let leftReservation = keepAliveReservations[ParkingEdgeMaskKey(monitorId: monitor.id, side: .left)] ??
                    .zero
                let rightReservation = keepAliveReservations[
                    ParkingEdgeMaskKey(monitorId: monitor.id, side: .right)
                ] ?? .zero
                switch side {
                case .top:
                    let leftInset: CGFloat = leftReservation.sanitizedTop > 0 ? 1 : 0
                    let rightInset: CGFloat = rightReservation.sanitizedTop > 0 ? 1 : 0
                    frame.origin.x += leftInset
                    frame.size.width = max(0, frame.size.width - leftInset - rightInset)
                case .bottom:
                    let leftInset: CGFloat = leftReservation.sanitizedBottom > 0 ? 1 : 0
                    let rightInset: CGFloat = rightReservation.sanitizedBottom > 0 ? 1 : 0
                    frame.origin.x += leftInset
                    frame.size.width = max(0, frame.size.width - leftInset - rightInset)
                case .left,
                     .right:
                    break
                }
            }
            guard !frame.isNull, !frame.isInfinite,
                  frame.origin.x.isFinite, frame.origin.y.isFinite,
                  frame.size.hasFinitePositiveDimensions()
            else { return }
            masks.append(DesiredParkingEdgeMask(key: key, frame: frame, navigation: navigation))
        }
    }

    func edgePicturePresentation(for entry: borrowing WindowState) -> NiriEdgePicturePresentation? {
        guard entry.layoutReason == .standard,
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry)
        else { return nil }
        if let hidden = entry.hiddenState, hidden.offscreenSide == nil { return nil }
        return controller.niriEdgePictures.presentation(for: entry.token)
    }

    func islandSurfaces() -> [DesiredIslandSurface] {
        guard controller.settings.island.enabled else { return [] }
        let topology = spaceTopology
        return monitors.map { monitor in
            DesiredIslandSurface(
                monitor: monitor,
                fullscreen: topology.isDisplayShowingFullscreenSpace(on: monitor) == true,
                navigation: controller.workspaceBarManager.hasShellIsland(on: monitor)
                    ? islandNavigation(on: monitor) : nil,
                reservedInsets: controller.workspaceBarReservedInsets(for: monitor)
            )
        }
    }

    private func islandNavigation(on monitor: Monitor) -> IslandNavigationSnapshot? {
        let manager = controller.workspaceManager
        guard let workspace = manager.activeWorkspaceOrFirst(on: monitor.id) else { return nil }
        let entries = manager.barVisibleEntries(in: workspace.id, showFloatingWindows: true)
        var remaining: [WindowToken: WindowState] = [:]
        remaining.reserveCapacity(entries.count)
        for entry in entries {
            remaining[entry.token] = entry
        }
        var windows: [IslandNavigationSnapshot.Window] = []
        windows.reserveCapacity(entries.count)
        let layout = manager.activeLayoutKind(for: workspace.id)
        if layout == .niri {
            for (index, column) in manager.layoutTopology(for: workspace.id).columns.enumerated() {
                for tile in NiriMemberOrder.screenOrder(column) {
                    if let entry = remaining.removeValue(forKey: tile.token) {
                        windows.append(islandWindow(entry, column: index + 1))
                    }
                }
            }
        }
        for entry in entries where remaining.removeValue(forKey: entry.token) != nil {
            windows.append(islandWindow(entry, column: 0))
        }
        let focused = islandFocus(
            in: windows,
            selected: manager.selectedManagedToken,
            remembered: manager.focusSessionSnapshot.lastFocusedByWorkspace[workspace.id]
        )
        let dwindle = layout == .dwindle ? manager.dwindleEngine?.existingState(for: workspace.id) : nil
        let split: DwindleOrientation? = if let dwindle, let focused {
            dwindle.leafByToken[focused]?.parent?.splitOrientation
        } else {
            nil
        }
        return IslandNavigationSnapshot(
            workspace: workspace.name,
            name: controller.settings.workspaces.displayName(for: workspace.name),
            layout: layout.rawValue,
            focused: focused,
            windows: windows,
            dwindleSplit: split,
            dwindlePreselect: dwindle?.preselection
        )
    }

    private func islandFocus(
        in windows: [IslandNavigationSnapshot.Window], selected: WindowToken?, remembered: WindowToken?
    ) -> WindowToken? {
        var focused: WindowToken?
        for window in windows {
            if window.token == selected { return selected }
            if window.token == remembered { focused = remembered }
        }
        return focused
    }

    private func islandWindow(_ entry: WindowState, column: Int) -> IslandNavigationSnapshot.Window {
        if let hosted = entry.target.hostedMetadata {
            return IslandNavigationSnapshot.Window(
                token: entry.token,
                bundle: hosted.appId,
                name: hosted.title,
                title: hosted.title,
                column: column
            )
        }
        let cache = controller.appInfoCache
        let info = cache.hasCachedInfo(for: entry.pid) ? cache.info(for: entry.pid) : nil
        let name = info?.name ?? "Unknown"
        let title = AXWindowService.cachedTitle(windowId: UInt32(entry.windowId))
            ?? entry.managedReplacementMetadata?.title
        return IslandNavigationSnapshot.Window(
            token: entry.token,
            bundle: entry.managedReplacementMetadata?.bundleId ?? info?.bundleId ?? "",
            name: name,
            title: title ?? "",
            column: column
        )
    }
}
