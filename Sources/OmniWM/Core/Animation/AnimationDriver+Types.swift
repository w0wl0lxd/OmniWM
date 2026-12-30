// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension AnimationDriver {
    struct GestureSessionID: Equatable {
        let rawValue: UInt64
    }

    final class ViewportGesture {
        private static let minimumFlingVelocity: Double = 100.0

        let tracker = SwipeTracker()
        let isTrackpad: Bool
        let sessionID: GestureSessionID
        private(set) var normFactor: Double = 1.0
        private(set) var lastUpdateTime: TimeInterval
        private var releaseTime: TimeInterval?
        var needsLayout = false

        init(
            isTrackpad: Bool,
            sessionID: GestureSessionID,
            livenessTimestamp: TimeInterval
        ) {
            self.isTrackpad = isTrackpad
            self.sessionID = sessionID
            lastUpdateTime = livenessTimestamp
        }

        var relativeOffset: Double {
            let offset = tracker.position * normFactor
            return offset.isFinite ? offset : 0
        }

        var velocity: Double {
            let trackedVelocity = releaseTime.map(tracker.flickVelocity(atRelease:)) ?? tracker.velocity()
            let scaledVelocity = trackedVelocity * normFactor
            guard scaledVelocity.isFinite else { return 0 }
            return abs(scaledVelocity) < Self.minimumFlingVelocity ? 0 : scaledVelocity
        }

        var relativeProjectedOffset: Double {
            let projectedOffset = relativeOffset - velocity / DecelerationAnimation.decayRate
            return projectedOffset.isFinite ? projectedOffset : relativeOffset
        }

        func update(
            delta: Double,
            timestamp: TimeInterval,
            viewportWidth: Double,
            livenessTimestamp: TimeInterval
        ) {
            guard delta.isFinite,
                  timestamp.isFinite,
                  viewportWidth.isFinite,
                  livenessTimestamp.isFinite
            else { return }
            guard tracker.push(delta: delta, timestamp: timestamp) else { return }
            releaseTime = nil
            noteUpdate(viewportWidth: viewportWidth, livenessTimestamp: livenessTimestamp)
        }

        func release(timestamp: TimeInterval, viewportWidth: Double, livenessTimestamp: TimeInterval) {
            guard timestamp.isFinite, viewportWidth.isFinite, livenessTimestamp.isFinite else { return }
            releaseTime = timestamp
            noteUpdate(viewportWidth: viewportWidth, livenessTimestamp: livenessTimestamp)
        }

        private func noteUpdate(viewportWidth: Double, livenessTimestamp: TimeInterval) {
            lastUpdateTime = livenessTimestamp
            if isTrackpad {
                let nextNormFactor = viewportWidth / AnimationDriver.gestureWorkingAreaMovement
                normFactor = nextNormFactor.isFinite ? nextNormFactor : 1
            }
        }
    }

    enum ViewportMotion {
        case gesture(ViewportGesture)
        case spring(SpringAnimation)
        case deceleration(DecelerationAnimation)
        case edgeScroll(EdgeScrollAnimation)
    }

    enum TickResult: Equatable {
        case inactive
        case running
        case expiredGesture(relativeOffset: Double, sessionID: GestureSessionID)

        var isRunning: Bool {
            self == .running
        }
    }

    struct GestureEndSample {
        let relativeOffset: Double
        let relativeProjectedOffset: Double
    }
}
