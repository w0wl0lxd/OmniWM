// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

extension NiriEdgePictures {
    func restackMountedPictures(forceOrdering: Bool) {
        guard !pictures.isEmpty else { return }
        let focusedWindowId = orderingWindowId()
        for (token, picture) in pictures {
            guard let surface = picture.surface else { continue }
            let target = focusedWindowId ?? token.windowId
            if forceOrdering {
                surface.restack(below: target)
            } else {
                surface.setOrderingTarget(target)
            }
        }
    }
}
