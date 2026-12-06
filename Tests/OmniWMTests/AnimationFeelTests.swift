// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class AnimationFeelTests: XCTestCase {
    private let base = SpringConfig.niriWindowMovement

    func testBalancedLeavesEverySpringUnchanged() {
        let configs: [SpringConfig] = [
            .niriWindowMovement, .niriHorizontalViewMovement, .niriWindowResize, WorkspaceSwipeMotion.springConfig
        ]
        for config in configs {
            XCTAssertEqual(AnimationFeel.balanced.tuned(config), config)
            XCTAssertEqual(MotionSnapshot(animationsEnabled: true).scaled(config), config)
        }
    }

    func testDefaultSnapshotMatchesTheBalancedSnapshot() {
        XCTAssertEqual(
            MotionSnapshot(animationsEnabled: true),
            MotionSnapshot(animationsEnabled: true, animationSpeed: 1, animationFeel: .balanced)
        )
        XCTAssertEqual(MotionPolicy().snapshot().animationFeel, .balanced)
        XCTAssertEqual(SettingsExport.defaults().animationFeel, .balanced)
    }

    func testEachPresetChangesStiffnessAndDampingOfASpring() {
        let snappy = AnimationFeel.snappy.tuned(base)
        XCTAssertEqual(snappy.stiffness, base.stiffness * 2)
        XCTAssertEqual(snappy.dampingRatio, base.dampingRatio * 1.1)

        let smooth = AnimationFeel.smooth.tuned(base)
        XCTAssertEqual(smooth.stiffness, base.stiffness * 0.5)
        XCTAssertEqual(smooth.dampingRatio, base.dampingRatio * 1.15)

        for feel in [AnimationFeel.snappy, .smooth] {
            let tuned = feel.tuned(base)
            XCTAssertEqual(tuned.epsilon, base.epsilon)
            XCTAssertEqual(tuned.velocityEpsilon, base.velocityEpsilon)
            XCTAssertGreaterThanOrEqual(tuned.dampingRatio, 1, "A preset must not make the spring overshoot")
        }
    }

    func testPresetsOrderFromSnappyThroughSmooth() {
        let stiffness = AnimationFeel.allCases.map { $0.tuned(base).stiffness }
        XCTAssertEqual(stiffness, stiffness.sorted(by: >))
        XCTAssertEqual(AnimationFeel.allCases, [.snappy, .balanced, .smooth])
    }

    func testAnimationSpeedStacksOnTopOfThePreset() {
        let snapshot = MotionSnapshot(animationsEnabled: true, animationSpeed: 2, animationFeel: .snappy)
        let scaled = snapshot.scaled(base)

        XCTAssertEqual(scaled.stiffness, base.stiffness * 2 * 2 * 2)
        XCTAssertEqual(scaled.dampingRatio, base.dampingRatio * 1.1)
    }

    func testCubicDurationsFollowThePreset() {
        let cubic = CubicConfig.hyprlandDwindle
        XCTAssertEqual(MotionSnapshot(animationsEnabled: true).scaled(cubic).duration, cubic.duration)

        let snappy = MotionSnapshot(animationsEnabled: true, animationFeel: .snappy).scaled(cubic)
        let smooth = MotionSnapshot(animationsEnabled: true, animationFeel: .smooth).scaled(cubic)
        XCTAssertLessThan(snappy.duration, cubic.duration)
        XCTAssertGreaterThan(smooth.duration, cubic.duration)
    }

    func testMotionPolicySnapshotCarriesTheFeel() {
        let policy = MotionPolicy(animationsEnabled: true, animationSpeed: 1, animationFeel: .smooth)
        XCTAssertEqual(policy.snapshot().animationFeel, .smooth)
        policy.animationFeel = .snappy
        XCTAssertEqual(policy.snapshot().animationFeel, .snappy)
    }

    func testAnimationFeelRoundTripsThroughTOMLAndDefaultsWhenOmitted() throws {
        var export = SettingsExport.defaults()
        for feel in AnimationFeel.allCases {
            export.animationFeel = feel
            let data = try SettingsTOMLCodec.encode(export)
            XCTAssertEqual(try SettingsTOMLCodec.decode(data).animationFeel, feel)
            XCTAssertFalse(SettingsTOMLCodec.unknownKeyPaths(in: data).contains("general.animationFeel"))
        }

        var defaults = SettingsExport.defaults()
        defaults.animationFeel = .balanced
        let text = try XCTUnwrap(String(data: SettingsTOMLCodec.encode(defaults), encoding: .utf8))
        let trimmed = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("animationFeel = ") }
            .joined(separator: "\n")
        let decoded = try SettingsTOMLCodec.decode(Data(trimmed.utf8))
        XCTAssertEqual(decoded.animationFeel, .balanced)
    }
}
