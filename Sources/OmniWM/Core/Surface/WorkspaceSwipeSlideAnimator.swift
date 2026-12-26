// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import QuartzCore

// Hands a settling workspace slide to the render server. The model offset of a layer is where the slide ends, and each
// spring adds the distance that is still left. That distance is the same for every layer of the slide, so all of them
// carry the same animations. A chained slide keeps the springs of its predecessor with their original begin times.
struct WorkspaceSwipeSlideAnimator {
    private static let keyPrefix = "workspaceSlide."

    let travel: CGVector
    private let springs: [Spring]

    // `travel` is the offset that one unit of progress adds. It is aligned to device pixels, so that the layers rest on
    // whole pixels at both ends when their model offsets are multiples of the aligned value.
    init(
        motion: WorkspaceSwipeMotion, travel: CGVector, scale: CGFloat,
        carrying predecessor: WorkspaceSwipeSlideAnimator? = nil
    ) {
        let travel = Self.pixelAligned(travel, scale: scale)
        let inherited = predecessor?.springs ?? []
        self.travel = travel
        guard let progress = motion.spring else {
            springs = inherited
            return
        }
        var springs = inherited.filter { !$0.progress.isComplete(at: progress.startTime) }
        if let own = Spring(progress: progress, travel: travel) { springs.append(own) }
        self.springs = springs
    }

    var isEmpty: Bool {
        springs.isEmpty
    }

    var endTime: CFTimeInterval? {
        springs.map { $0.progress.startTime + $0.progress.duration }.max()
    }

    func isComplete(at time: CFTimeInterval) -> Bool {
        springs.allSatisfy { $0.progress.isComplete(at: time) }
    }

    func remaining(at time: CFTimeInterval) -> CGVector {
        sum { $0.remaining(at: time) }
    }

    func velocity(at time: CFTimeInterval) -> CGVector {
        sum { $0.velocity(at: time) }
    }

    func makeAnimations() -> [CASpringAnimation] {
        springs.map { $0.makeAnimation() }
    }

    // Call this in the transaction that sets the final model offsets.
    func install(on layers: [CALayer]) {
        for layer in layers {
            Self.remove(from: layer)
            for (index, animation) in makeAnimations().enumerated() {
                layer.add(animation, forKey: Self.keyPrefix + String(index))
            }
        }
    }

    static func remove(from layer: CALayer) {
        for key in layer.animationKeys() ?? [] where key.hasPrefix(keyPrefix) {
            layer.removeAnimation(forKey: key)
        }
    }

    private func sum(_ value: (Spring) -> CGVector) -> CGVector {
        springs.reduce(into: .zero) { total, spring in
            let part = value(spring)
            total.dx += part.dx
            total.dy += part.dy
        }
    }

    private static func pixelAligned(_ travel: CGVector, scale: CGFloat) -> CGVector {
        guard travel.dx.isFinite, travel.dy.isFinite else { return .zero }
        guard scale.isFinite, scale > 0 else { return travel }
        return CGVector(dx: (travel.dx * scale).rounded() / scale, dy: (travel.dy * scale).rounded() / scale)
    }
}

extension WorkspaceSwipeSlideAnimator {
    private struct Spring {
        let progress: SpringAnimation
        let travel: CGVector
        private let normalizedVelocity: Double

        init?(progress: SpringAnimation, travel: CGVector) {
            let distance = progress.target - progress.from
            guard travel != .zero, distance != 0, progress.duration > 0 else { return nil }
            let normalizedVelocity = progress.velocity(at: progress.startTime) / distance
            guard normalizedVelocity.isFinite else { return nil }
            self.progress = progress
            self.travel = travel
            self.normalizedVelocity = normalizedVelocity
        }

        func remaining(at time: CFTimeInterval) -> CGVector {
            scaled(progress.value(at: time) - progress.target)
        }

        func velocity(at time: CFTimeInterval) -> CGVector {
            scaled(progress.velocity(at: time))
        }

        func makeAnimation() -> CASpringAnimation {
            let start = scaled(progress.from - progress.target)
            let animation = CASpringAnimation(keyPath: "position")
            animation.mass = 1
            animation.stiffness = progress.config.stiffness
            animation.damping = 2 * progress.config.dampingRatio * progress.config.stiffness.squareRoot()
            animation.initialVelocity = normalizedVelocity
            animation.isAdditive = true
            animation.fromValue = NSValue(point: CGPoint(x: start.dx, y: start.dy))
            animation.toValue = NSValue(point: .zero)
            animation.beginTime = progress.startTime
            animation.duration = progress.duration
            animation.fillMode = .backwards
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            return animation
        }

        private func scaled(_ progress: Double) -> CGVector {
            CGVector(dx: travel.dx * progress, dy: travel.dy * progress)
        }
    }
}
