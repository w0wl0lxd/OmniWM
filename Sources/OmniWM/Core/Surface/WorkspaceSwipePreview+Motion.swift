// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import QuartzCore

extension WorkspaceSwipePreview {
    func installSilhouettes(_ scene: Scene, frames: [WindowHandle: OverviewPreviewFrame], snapshot: SourceSnapshot?) {
        guard let glassMask else { return }
        if sourceMask !== trailing?.silhouette { sourceMask?.removeFromSuperlayer() }
        destinationMask?.removeFromSuperlayer()

        func silhouette(_ items: [Item], usesSnapshot: Bool) -> CALayer {
            let windows = items.compactMap { item -> CGRect? in
                if !usesSnapshot, frames[item.handle] != nil, freshness[item.handle]?.needsBlur == false {
                    return nil
                }
                return item.frame
            }
            let layer = WorkspaceSwipeGlass.makeSilhouette(of: windows, in: scene.key.frame)
            layer.masksToBounds = true
            glassMask.addSublayer(layer)
            return layer
        }
        sourceMask = silhouette(scene.source, usesSnapshot: snapshot != nil)
        destinationMask = silhouette(scene.destination, usesSnapshot: false)
        destinationMask?.isHidden = true
    }

    func moveLayers(
        source: CGVector, destination: CGVector, scale: CGFloat, animation: WorkspaceSwipeSlideAnimator?
    ) {
        let origin = Self.translation(source, scale: scale)
        let target = Self.translation(destination, scale: scale)
        sourceLayer?.setAffineTransform(origin)
        sourceMask?.setAffineTransform(origin)
        destinationLayer?.setAffineTransform(target)
        destinationLayer?.isHidden = false
        destinationMask?.setAffineTransform(target)
        destinationMask?.isHidden = false
        updateTrailing(source: source, destination: destination, scale: scale, animating: animation != nil)
        guard animation != nil || isAnimatingSlide else { return }
        isAnimatingSlide = animation != nil
        let layers = [sourceLayer, destinationLayer, sourceMask, destinationMask, trailing?.layer, trailing?.silhouette]
            .compactMap(\.self)
        if let animation {
            animation.install(on: layers)
        } else {
            for layer in layers { WorkspaceSwipeSlideAnimator.remove(from: layer) }
        }
    }

    func pictureStats(for items: [Item], source: Bool) -> WorkspaceSlideTiming.Pictures {
        if source, presentedSourceSnapshot != nil, let time = snapshotState.capturedAt {
            return .init(ages: [now() - time])
        }
        let time = now()
        return .init(ages: items.map { item -> TimeInterval? in
            guard let frame = contents[item.handle]?.first(where: { $0.isSource == source })?.preview,
                  let state = freshness[item.handle], state.frame === frame else { return nil }
            return time - state.capturedAt
        })
    }
}
