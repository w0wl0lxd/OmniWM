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

struct ParkingEdgeKeepAliveReservation: Equatable, Sendable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    static let zero = Self()

    var sanitizedTop: CGFloat {
        top.isFinite && top > 0 ? top : 0
    }

    var sanitizedBottom: CGFloat {
        bottom.isFinite && bottom > 0 ? bottom : 0
    }

    var isEmpty: Bool {
        sanitizedTop == 0 && sanitizedBottom == 0
    }
}

struct DesiredParkingEdgeMask: Equatable {
    let key: ParkingEdgeMaskKey
    let frame: CGRect
    var navigation: ParkingEdgeNavigation?
    var drawsMask = true
    var firstKeepAliveCapFrame: CGRect?
    var secondKeepAliveCapFrame: CGRect?

    init(
        key: ParkingEdgeMaskKey,
        frame: CGRect,
        navigation: ParkingEdgeNavigation? = nil,
        drawsMask: Bool = true,
        firstKeepAliveCapFrame: CGRect? = nil,
        secondKeepAliveCapFrame: CGRect? = nil
    ) {
        self.key = key
        self.frame = frame
        self.navigation = navigation
        self.drawsMask = drawsMask
        self.firstKeepAliveCapFrame = firstKeepAliveCapFrame
        self.secondKeepAliveCapFrame = secondKeepAliveCapFrame
    }

    init(
        key: ParkingEdgeMaskKey,
        frame: CGRect,
        navigation: ParkingEdgeNavigation? = nil,
        drawsMask: Bool = true,
        keepAliveCapFrames: [CGRect]
    ) {
        self.key = key
        self.frame = frame
        self.navigation = navigation
        self.drawsMask = drawsMask
        firstKeepAliveCapFrame = keepAliveCapFrames.first
        secondKeepAliveCapFrame = keepAliveCapFrames.dropFirst().first
    }

    var keepAliveCapFrames: [CGRect] {
        get {
            var frames: [CGRect] = []
            if let first = firstKeepAliveCapFrame {
                frames.append(first)
            }
            if let second = secondKeepAliveCapFrame {
                frames.append(second)
            }
            return frames
        }
        set {
            firstKeepAliveCapFrame = newValue.first
            secondKeepAliveCapFrame = newValue.dropFirst().first
        }
    }

    var hasKeepAliveCaps: Bool {
        drawsMask && (firstKeepAliveCapFrame != nil || secondKeepAliveCapFrame != nil)
    }

    private static func isValidKeepAliveCap(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.size.hasFinitePositiveDimensions()
    }

    var effectiveKeepAliveCapFrames: [CGRect] {
        guard hasKeepAliveCaps else { return [] }
        var frames: [CGRect] = []
        if let first = firstKeepAliveCapFrame, Self.isValidKeepAliveCap(first) {
            frames.append(first)
        }
        if let second = secondKeepAliveCapFrame, Self.isValidKeepAliveCap(second) {
            frames.append(second)
        }
        return frames
    }

    var opaqueBodyFrame: CGRect {
        guard hasKeepAliveCaps,
              !frame.isNull, !frame.isInfinite,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.size.hasFinitePositiveDimensions()
        else {
            return frame
        }
        let caps = effectiveKeepAliveCapFrames
        guard !caps.isEmpty else {
            return frame
        }
        var minX = frame.minX
        var maxX = frame.maxX
        var minY = frame.minY
        var maxY = frame.maxY
        var changed = true
        while changed {
            changed = false
            switch key.side {
            case .left,
                 .right:
                for cap in caps {
                    if cap.minY <= minY + 0.001, cap.maxY > minY {
                        minY = min(maxY, cap.maxY)
                        changed = true
                    }
                    if cap.maxY >= maxY - 0.001, cap.minY < maxY {
                        maxY = max(minY, cap.minY)
                        changed = true
                    }
                }
            case .top,
                 .bottom:
                for cap in caps {
                    if cap.minX <= minX + 0.001, cap.maxX > minX {
                        minX = min(maxX, cap.maxX)
                        changed = true
                    }
                    if cap.maxX >= maxX - 0.001, cap.minX < maxX {
                        maxX = max(minX, cap.minX)
                        changed = true
                    }
                }
            }
        }
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }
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
