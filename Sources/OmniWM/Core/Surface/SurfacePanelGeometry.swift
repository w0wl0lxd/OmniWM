// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

enum SurfacePanelGeometry {
    static func backingFrame(for frame: CGRect) -> CGRect {
        guard !frame.isNull, !frame.isInfinite,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.size.width.isFinite, frame.size.height.isFinite,
              frame.size.width >= 0, frame.size.height >= 0
        else { return .zero }
        return CGRect(
            x: frame.minX.rounded(.down), y: frame.minY.rounded(.down),
            width: frame.width.rounded(.up), height: frame.height.rounded(.up)
        )
    }
}
