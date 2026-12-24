// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct BorderPresentation: Equatable {
    var windowId: UInt32
    var displayFrame: CGRect
    var scale: CGFloat
    var otherDisplayFrames: [CGRect] = []
    var isMoving = false

    var clipsToSourceDisplay = false

    func displayClip(for frame: CGRect) -> CGRect? {
        if clipsToSourceDisplay { return displayFrame }
        return NiriEdgePictureGeometry
            .overlapsDisplay(frame, otherDisplayFrames: otherDisplayFrames) ? displayFrame : nil
    }
}

struct DesiredBorderSurface: Equatable {
    var token: WindowToken
    var frame: CGRect
    var config: BorderConfig
    var presentation: BorderPresentation?
    var isMoving = false

    var windowId: Int {
        token.windowId
    }
}

struct DesiredBarSurface: Equatable {
    var monitor: Monitor
    var visible: Bool
    var snapshot: WorkspaceBarSnapshot
    var retainWhileHidden = false

    var isRetained: Bool {
        visible || retainWhileHidden
    }
}

struct DesiredIslandSurface: Equatable {
    var monitor: Monitor
    var fullscreen: Bool
    var navigation: IslandNavigationSnapshot?
    var reservedInsets = Struts.zero
}

struct ParkingEdgeMaskKey: Hashable {
    enum Side: String, Hashable {
        case left
        case right
        case top
        case bottom

        var step: Int {
            switch self {
            case .left,
                 .bottom: -1
            case .right,
                 .top: 1
            }
        }

        func frame(in bounds: CGRect) -> CGRect {
            switch self {
            case .left: CGRect(x: bounds.minX, y: bounds.minY, width: 1, height: bounds.height)
            case .right: CGRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height)
            case .top: CGRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1)
            case .bottom: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 1)
            }
        }
    }

    let monitorId: Monitor.ID
    let side: Side
}

struct DesiredParkingEdgeMask: Equatable {
    let key: ParkingEdgeMaskKey
    let frame: CGRect
    var navigation: ParkingEdgeNavigation?
    var drawsMask = true
}

struct ParkingEdgeNavigation: Equatable {
    let workspaceId: WorkspaceDescriptor.ID
    let target: WindowToken
    let hoverEnabled: Bool
}

// The per-window facts that the windows query reports and that the workspace bar projection and the Niri column
// summary do not carry. Derived only while a windows-changed or layout-changed subscriber exists.
struct DesiredWindowFlags: Equatable {
    var workspaceId: WorkspaceDescriptor.ID
    var mode: TrackedWindowMode
    var layoutReason: LayoutReason
    var isFullscreen: Bool
    var isHidden: Bool
    var scratchpadIndex: Int?
}

struct DesiredSurfaceScene: Equatable {
    var border: DesiredBorderSurface?
    var tabRails: [TabRailInfo] = []
    var tabRailStyle: TabRailStyle = .compact
    var placeholders: [NativeFullscreenPlaceholderUpdate] = []
    var bars: [DesiredBarSurface] = []
    var islands: [DesiredIslandSurface] = []
    var parkingEdgeMasks: [DesiredParkingEdgeMask] = []
    var niriColumns: [WorkspaceDescriptor.ID: NiriColumnSummary] = [:]
    var niriColumnsAreFlexOnly = false

    static let empty = DesiredSurfaceScene()

    mutating func applyTabRailGeometry(
        _ commands: [TabRailGeometryCommand],
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        for command in commands where command.key.workspaceId == workspaceId {
            guard let index = tabRails.firstIndex(where: { $0.key == command.key }) else { continue }
            tabRails[index] = tabRails[index].applying(command)
        }
    }
}
