// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

enum SurfaceDerivation {
    private enum BorderFramePolicy {
        case complete
        case animation(previous: DesiredBorderSurface?)
    }

    @MainActor
    static func derive(world: WorldView) -> DesiredSurfaceScene {
        var retainedBounds: SettledBorderBounds?
        return derive(world: world, retainedBounds: &retainedBounds)
    }

    @MainActor
    static func derive(world: borrowing WorldView, retainedBounds: inout SettledBorderBounds?) -> DesiredSurfaceScene {
        guard world.hasStartedServices else { return .empty }
        let niriColumnsForIPC = world.publishesNiriColumnsToIPC
        let niriColumnsAreFlexOnly = !niriColumnsForIPC && world.observesScriptLayout
        return DesiredSurfaceScene(
            border: deriveBorder(world: world, retainedBounds: &retainedBounds),
            tabRails: world.tabRailInfos(),
            tabRailStyle: world.tabRailStyle,
            placeholders: world.nativeFullscreenPlaceholders(),
            bars: world.barSurfaces(),
            islands: world.islandSurfaces(),
            parkingEdgeMasks: world.parkingEdgeMasks(),
            niriColumns: niriColumnsForIPC || niriColumnsAreFlexOnly
                ? world.niriColumnSummaries(usesLiveBackingScale: niriColumnsForIPC) : [:],
            niriColumnsAreFlexOnly: niriColumnsAreFlexOnly
        )
    }

    static func deriveParkingEdgeMasks(
        monitors: [Monitor],
        spaceTopology: SpaceTopology,
        keepAliveReservations: [ParkingEdgeMaskKey: ParkingEdgeKeepAliveReservation]? = nil
    ) -> [DesiredParkingEdgeMask] {
        let width: CGFloat = 1
        var masks: [DesiredParkingEdgeMask] = []
        masks.reserveCapacity(monitors.count * 2)

        for monitor in monitors {
            guard spaceTopology.isDisplayShowingFullscreenSpace(on: monitor) != true else { continue }
            let frame = monitor.visibleFrame
            guard !frame.isNull,
                  !frame.isInfinite,
                  frame.origin.x.isFinite,
                  frame.origin.y.isFinite,
                  frame.size.width.isFinite,
                  frame.size.height.isFinite,
                  frame.size.width >= width * 2,
                  frame.size.height > 0
            else { continue }

            let leftFrame = CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height)
            appendParkingEdgeMask(
                side: .left,
                frame: leftFrame,
                monitorId: monitor.id,
                keepAliveReservations: keepAliveReservations,
                to: &masks
            )

            let rightFrame = CGRect(x: frame.maxX - width, y: frame.minY, width: width, height: frame.height)
            appendParkingEdgeMask(
                side: .right,
                frame: rightFrame,
                monitorId: monitor.id,
                keepAliveReservations: keepAliveReservations,
                to: &masks
            )
        }

        return masks
    }

    private static func appendParkingEdgeMask(
        side: ParkingEdgeMaskKey.Side,
        frame: CGRect,
        monitorId: Monitor.ID,
        keepAliveReservations: [ParkingEdgeMaskKey: ParkingEdgeKeepAliveReservation]?,
        to masks: inout [DesiredParkingEdgeMask]
    ) {
        let key = ParkingEdgeMaskKey(monitorId: monitorId, side: side)
        let caps: (CGRect?, CGRect?) = if let keepAliveReservations, !keepAliveReservations.isEmpty {
            keepAliveCapPair(
                for: frame,
                side: side,
                reservation: keepAliveReservations[key] ?? .zero
            )
        } else {
            (nil, nil)
        }
        masks.append(
            DesiredParkingEdgeMask(
                key: key,
                frame: frame,
                firstKeepAliveCapFrame: caps.0,
                secondKeepAliveCapFrame: caps.1
            )
        )
    }

    private static func keepAliveCapPair(
        for edgeFrame: CGRect,
        side: ParkingEdgeMaskKey.Side,
        reservation: ParkingEdgeKeepAliveReservation
    ) -> (CGRect?, CGRect?) {
        guard !reservation.isEmpty,
              !edgeFrame.isNull, !edgeFrame.isInfinite,
              edgeFrame.origin.x.isFinite, edgeFrame.origin.y.isFinite,
              edgeFrame.size.hasFinitePositiveDimensions()
        else {
            return (nil, nil)
        }
        switch side {
        case .left,
             .right:
            var remainingHeight = edgeFrame.height
            var first: CGRect?
            var second: CGRect?
            let topHeight = min(reservation.sanitizedTop, remainingHeight)
            if topHeight > 0 {
                first = CGRect(
                    x: edgeFrame.minX,
                    y: edgeFrame.maxY - topHeight,
                    width: edgeFrame.width,
                    height: topHeight
                )
                remainingHeight -= topHeight
            }
            let bottomHeight = min(reservation.sanitizedBottom, remainingHeight)
            if bottomHeight > 0 {
                let bottomRect = CGRect(
                    x: edgeFrame.minX,
                    y: edgeFrame.minY,
                    width: edgeFrame.width,
                    height: bottomHeight
                )
                if first == nil {
                    first = bottomRect
                } else {
                    second = bottomRect
                }
            }
            return (first, second)
        case .top,
             .bottom:
            return (nil, nil)
        }
    }

    static func keepAliveCapFrames(
        for edgeFrame: CGRect,
        side: ParkingEdgeMaskKey.Side,
        reservation: ParkingEdgeKeepAliveReservation
    ) -> [CGRect] {
        let pair = keepAliveCapPair(for: edgeFrame, side: side, reservation: reservation)
        var caps: [CGRect] = []
        if let first = pair.0 {
            caps.append(first)
        }
        if let second = pair.1 {
            caps.append(second)
        }
        return caps
    }

    @MainActor
    static func deriveBorder(world: WorldView) -> DesiredBorderSurface? {
        var retainedBounds: SettledBorderBounds?
        return deriveBorder(world: world, retainedBounds: &retainedBounds)
    }

    @MainActor
    static func deriveBorder(
        world: borrowing WorldView,
        retainedBounds: inout SettledBorderBounds?
    ) -> DesiredBorderSurface? {
        deriveBorder(world: world, framePolicy: .complete, retainedBounds: &retainedBounds)
    }

    @MainActor
    static func deriveAnimationBorder(
        world: WorldView,
        previous: DesiredBorderSurface?
    ) -> DesiredBorderSurface? {
        var retainedBounds: SettledBorderBounds?
        return deriveBorder(world: world, framePolicy: .animation(previous: previous), retainedBounds: &retainedBounds)
    }

    @MainActor
    private static func deriveBorder(
        world: borrowing WorldView,
        framePolicy: BorderFramePolicy,
        retainedBounds: inout SettledBorderBounds?
    ) -> DesiredBorderSurface? {
        let sharedConfig = world.borderConfig
        guard sharedConfig.enabled else { return nil }
        guard let token = world.borderFocusToken,
              let entry = world.entry(for: token),
              entry.target.hostedMetadata?.role.isSheet != true, !entry.ruleEffects.hidesFocusBorder
        else {
            return nil
        }
        guard !world.hasPendingNativeFullscreenTransition(for: token) else { return nil }
        let lifecycle = world.borderLifecycle
        guard !lifecycle.hasPendingClose(for: entry) else { return nil }
        guard world.systemModalFocusToken != token else { return nil }
        let picture = world.edgePicturePresentation(for: entry)
        guard world.suppressedFocusToken != token,
              !world.hasPendingNativeFullscreenTransition(in: entry.workspaceId),
              !world.isWindowFullscreenInLayout(entry),
              picture != nil ||
              (world.isManagedWindowDisplayable(entry) && !lifecycle.isSuppressedByOrderOut(for: entry)
                  && !world.spaceTopology.isDesktopWindowCoveredByFullscreen(entry.windowId)),
              world.isWorkspaceVisible(entry.workspaceId)
        else {
            return nil
        }
        let frame: CGRect? = if let picture {
            picture.frame
        } else {
            borderFrame(
                for: entry,
                world: world,
                lifecycle: lifecycle,
                policy: framePolicy,
                retainedBounds: &retainedBounds
            )
        }
        guard let frame, isValidBorderFrame(frame) else { return nil }
        return DesiredBorderSurface(
            token: entry.token, frame: frame, config: sharedConfig.applying(entry.mode, entry.ruleEffects),
            presentation: picture.map(makeBorderPresentation),
            isMoving: world.hasMotion(in: entry.workspaceId)
        )
    }

    @inline(__always)
    private static func isValidBorderFrame(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite
            && frame.origin.x.isFinite && frame.origin.y.isFinite
            && frame.size.hasFinitePositiveDimensions()
    }

    @inline(__always)
    private static func makeBorderPresentation(_ picture: NiriEdgePicturePresentation) -> BorderPresentation {
        BorderPresentation(
            windowId: picture.windowId, displayFrame: picture.displayFrame, scale: picture.scale,
            otherDisplayFrames: picture.otherDisplayFrames, isMoving: picture.isMoving,
            clipsToSourceDisplay: picture.clipsToSourceDisplay
        )
    }

    @MainActor
    private static func borderFrame(
        for entry: borrowing WindowState,
        world: borrowing WorldView,
        lifecycle: borrowing WorldView.BorderLifecycle,
        policy: BorderFramePolicy,
        retainedBounds: inout SettledBorderBounds?
    ) -> CGRect? {
        switch policy {
        case .complete:
            if world.hasMotion(in: entry.workspaceId) {
                if let planned = world.cachedBorderFrame(for: entry) { return planned }
                return world.borderFrame(for: entry)
            }
            return world.settledBorderFrame(for: entry, lifecycle: lifecycle, retainedBounds: &retainedBounds)
        case let .animation(previous):
            if let cached = world.cachedBorderFrame(for: entry) {
                return cached
            }
            guard previous?.token == entry.token else { return nil }
            return previous?.frame
        }
    }
}
