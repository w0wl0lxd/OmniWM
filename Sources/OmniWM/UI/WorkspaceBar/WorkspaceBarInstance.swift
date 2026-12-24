// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
final class WorkspaceBarInstance {
    private struct MeasuredLength {
        let key: WorkspaceBarMeasurementKey
        let length: CGFloat
    }

    let monitorId: Monitor.ID
    private let measurementView: NSHostingView<WorkspaceBarMeasurementView>
    let model: WorkspaceBarModel

    var primary: WorkspaceBarIslandPanel
    var secondary: WorkspaceBarIslandPanel?
    var compactAppleMenu: CompactAppleMenuPanel?
    var compactAppleMenuActive = false
    var monitor: Monitor
    private var measuredLengths: [WorkspaceBarIslandSlice: MeasuredLength] = [:]
    var screenDisplayId: CGDirectDisplayID?

    init(
        monitor: Monitor,
        primary: WorkspaceBarIslandPanel,
        measurementView: NSHostingView<WorkspaceBarMeasurementView>,
        model: WorkspaceBarModel,
        screenDisplayId: CGDirectDisplayID?
    ) {
        monitorId = monitor.id
        self.monitor = monitor
        self.primary = primary
        self.measurementView = measurementView
        self.model = model
        self.screenDisplayId = screenDisplayId
    }

    static func splits(
        _ snapshot: WorkspaceBarSnapshot,
        geometry: WorkspaceBarGeometry,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> Bool {
        resolved.notchMode.isSplit
            && snapshot.items.contains(where: \.isFocused)
            && geometry.splitAvailableWidths(monitor: monitor, resolved: resolved) != nil
    }

    static func scratchpadWidth(
        on slice: WorkspaceBarIslandSlice,
        geometry: WorkspaceBarGeometry,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> CGFloat {
        if slice == .active {
            geometry.splitAvailableWidths(monitor: monitor, resolved: resolved)?.active ?? monitor.frame.width
        } else if slice == .secondary {
            geometry.splitAvailableWidths(monitor: monitor, resolved: resolved)?.secondary ?? monitor.frame.width
        } else if resolved.notchMode == .fillLeftOfNotch {
            geometry.frame(fittingLength: 0, monitor: monitor, resolved: resolved).width
        } else {
            geometry.availableWidth(monitor: monitor, resolved: resolved)
        }
    }

    func splitLayout(
        geometry: WorkspaceBarGeometry,
        snapshot: WorkspaceBarSnapshot,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> WorkspaceBarSplitLayout? {
        guard Self.splits(snapshot, geometry: geometry, monitor: monitor, resolved: resolved) else {
            return nil
        }
        return geometry.splitFrame(
            activeWidth: measuredLength(for: snapshot, slice: .active),
            secondaryWidth: snapshot.shellWidgets.contains { $0.island == .secondary }
                ? measuredLength(for: snapshot, slice: .secondary)
                : nil,
            monitor: monitor,
            resolved: resolved
        )
    }

    func islandFrames(
        geometry: WorkspaceBarGeometry,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> [CGRect] {
        let snapshot = model.snapshot
        if let split = splitLayout(geometry: geometry, snapshot: snapshot, monitor: monitor, resolved: resolved) {
            return [split.activeFrame, split.secondaryFrame].compactMap { $0 }
        }
        let length = resolved.fullWidth ? 0 : measuredLength(for: snapshot, slice: .all)
        return [geometry.frame(fittingLength: length, monitor: monitor, resolved: resolved)]
    }

    func measuredLength(for snapshot: WorkspaceBarSnapshot, slice: WorkspaceBarIslandSlice) -> CGFloat {
        let key = WorkspaceBarMeasurementKey(snapshot: snapshot, slice: slice)
        if let cached = measuredLengths[slice], cached.key == key {
            return cached.length
        }
        measurementView.rootView = WorkspaceBarMeasurementView(snapshot: snapshot, slice: slice)
        measurementView.layoutSubtreeIfNeeded()
        let length = snapshot.orientation.isVertical
            ? measurementView.fittingSize.height
            : measurementView.fittingSize.width
        measuredLengths[slice] = MeasuredLength(key: key, length: length)
        return length
    }

    // An island narrower than its widgets lays them out by zone, so they give way instead of spilling out.
    func updateOverflow(widths: [WorkspaceBarIslandSlice: CGFloat], snapshot: WorkspaceBarSnapshot) {
        let overflowing = snapshot.orientation.isVertical
            ? []
            : Set(widths.filter { measuredLength(for: snapshot, slice: $0.key) > $0.value }.keys)
        if model.clampsOverflowSlices != overflowing {
            model.clampsOverflowSlices = overflowing
        }
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        primary.panel.appearance = appearance
        primary.hostingView.appearance = appearance
        secondary?.panel.appearance = appearance
        secondary?.hostingView.appearance = appearance
        compactAppleMenu?.applyAppearance(appearance)
        if measurementView.appearance != appearance {
            measurementView.appearance = appearance
            measuredLengths = [:]
        }
    }

    func updateSnapshot(_ snapshot: borrowing WorkspaceBarSnapshot) {
        _ = model.updateSnapshot(snapshot)
    }

    func updateMonitor(_ monitor: Monitor, screen: NSScreen?) -> Bool {
        let nextScreenDisplayId = screen?.displayId

        if let currentScreenDisplayId = screenDisplayId,
           nextScreenDisplayId != currentScreenDisplayId
        {
            return false
        }

        if nextScreenDisplayId == nil, screenDisplayId != nil {
            return false
        }

        if self.monitor.backingScale != monitor.backingScale {
            measuredLengths = [:]
        }
        self.monitor = monitor
        screenDisplayId = nextScreenDisplayId
        primary.panel.targetScreen = screen
        secondary?.panel.targetScreen = screen
        compactAppleMenu?.panel.targetScreen = screen

        return true
    }

    func applyPanelSettings(resolved: ResolvedBarSettings) {
        primary.applySettings(resolved: resolved, monitor: monitor)
        secondary?.applySettings(resolved: resolved, monitor: monitor)
    }

    func surfaceId() -> String {
        "workspace-bar-\(String(describing: monitorId))"
    }

    func secondarySurfaceId() -> String {
        "workspace-bar-secondary-\(String(describing: monitorId))"
    }

    static let surfacePolicy = SurfacePolicy(
        kind: .workspaceBar,
        hitTestPolicy: .interactive,
        capturePolicy: .included,
        suppressesManagedFocusRecovery: false
    )
}
