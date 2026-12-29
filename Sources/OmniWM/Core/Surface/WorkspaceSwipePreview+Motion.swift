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

    func completeReturnFrame() {
        guard let panel else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let completed = panel.receivedReturnFrame()
        if completed, let scene {
            replaceLiveSilhouettes(for: scene)
            destinationMask?.isHidden = false
        }
        CATransaction.commit()
    }

    func refreshLiveSilhouettes() {
        guard glassMask != nil, let scene else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        replaceLiveSilhouettes(for: scene)
        CATransaction.commit()
    }

    private func replaceLiveSilhouettes(for scene: Scene) {
        guard glassMask != nil else { return }
        let previousSource = sourceMask
        let previousDestination = destinationMask
        sourceMask = nil
        destinationMask = nil
        var frames: [WindowHandle: OverviewPreviewFrame] = [:]
        for (handle, layers) in contents {
            if let preview = layers.first(where: { $0.preview != nil })?.preview {
                frames[handle] = preview
            }
        }
        installSilhouettes(scene, frames: frames, snapshot: sourceSnapshot)
        Self.adoptLayerMotion(from: previousSource, to: sourceMask)
        Self.adoptLayerMotion(from: previousDestination, to: destinationMask)
        previousSource?.removeFromSuperlayer()
        previousDestination?.removeFromSuperlayer()
    }

    private static func adoptLayerMotion(from source: CALayer?, to target: CALayer?) {
        guard let source, let target else { return }
        target.setAffineTransform(source.affineTransform())
        target.isHidden = source.isHidden
        for key in source.animationKeys() ?? [] {
            if let animation = source.animation(forKey: key) {
                target.add(animation, forKey: key)
            }
        }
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
