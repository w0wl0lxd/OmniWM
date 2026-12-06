// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension NiriLayoutEngine {
    // The state of a new column after one full-width toggle. A later toggle restores the default width.
    func initialMaximizedContainerSizingState(in workspaceId: WorkspaceDescriptor.ID) -> NiriContainerSizingState {
        let resolved = resolvedContainerResetPrimarySpan(in: workspaceId)
        let restoredWidth = ProportionalSize.proportion(resolved.proportion)
        return NiriContainerSizingState(
            width: restoredWidth,
            presetWidthIndex: nil,
            isFullWidth: true,
            savedWidth: restoredWidth,
            hasManualSingleWindowWidthOverride: true,
            height: .proportion(resolved.proportion)
        )
    }
}
