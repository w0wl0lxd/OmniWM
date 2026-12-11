// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

// The part of a snapshot that WorkspaceBarMeasurementView lays out: the shell widget slots of one
// island, the bar thickness, the orientation and the full-width fill of the solid black style.
// A snapshot change outside this key cannot change the fitting length.
struct WorkspaceBarMeasurementKey: Equatable {
    struct Widget: Equatable {
        let id: String
        let size: CGSize
        let lane: ShellLane
        let hasFailureBadge: Bool
    }

    let isVertical: Bool
    let barHeight: CGFloat
    let fillsWidth: Bool
    let widgets: [Widget]

    init(snapshot: WorkspaceBarSnapshot, slice: WorkspaceBarIslandSlice) {
        isVertical = snapshot.orientation.isVertical
        barHeight = snapshot.barHeight
        fillsWidth = snapshot.backgroundStyle == .solidBlack
        widgets = snapshot.shellWidgets.compactMap { widget in
            guard widget.island == slice else { return nil }
            return Widget(
                id: widget.id,
                size: widget.size,
                lane: widget.lane,
                hasFailureBadge: widget.failure != nil
            )
        }
    }
}
