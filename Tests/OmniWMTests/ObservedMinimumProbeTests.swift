// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

final class ObservedMinimumProbeEvidenceTests: XCTestCase {
    func testProbeClearsOnlyTheLearnedAxisAndRecordsTheTarget() {
        var evidence = ObservedSizeEvidence(minSize: CGSize(width: 701, height: 400))

        XCTAssertTrue(evidence.beginMinimumProbe(orientation: .horizontal, requested: 427, floor: 1))

        XCTAssertEqual(evidence.minSize, CGSize(width: 1, height: 400))
        XCTAssertEqual(evidence.probedTarget, CGSize(width: 427, height: 0))
        XCTAssertFalse(evidence.isEmpty)
    }

    func testProbeSkipsMinimumsThatTheAppReportsOrThatTheRequestMeets() {
        var reported = ObservedSizeEvidence(minSize: CGSize(width: 701, height: 1))
        XCTAssertFalse(reported.beginMinimumProbe(orientation: .horizontal, requested: 427, floor: 701))
        XCTAssertEqual(reported.minSize.width, 701)

        var met = ObservedSizeEvidence(minSize: CGSize(width: 701, height: 1))
        XCTAssertFalse(met.beginMinimumProbe(orientation: .horizontal, requested: 701, floor: 1))
        XCTAssertFalse(met.beginMinimumProbe(orientation: .horizontal, requested: 900, floor: 1))
        XCTAssertEqual(met.probedTarget, .zero)
    }

    func testAProbeAtTheSameTargetRunsOnlyOnce() {
        var evidence = ObservedSizeEvidence(minSize: CGSize(width: 701, height: 1))
        XCTAssertTrue(evidence.beginMinimumProbe(orientation: .horizontal, requested: 427, floor: 1))
        evidence.minSize.width = 701

        XCTAssertFalse(evidence.beginMinimumProbe(orientation: .horizontal, requested: 427, floor: 1))
        XCTAssertEqual(evidence.minSize.width, 701)
        XCTAssertTrue(evidence.beginMinimumProbe(orientation: .horizontal, requested: 500, floor: 1))
        XCTAssertEqual(evidence.probedTarget.width, 500)
    }

    func testCyclingBetweenTwoTargetsProbesEachOnlyOnce() {
        var evidence = ObservedSizeEvidence(minSize: CGSize(width: 574, height: 1))
        var results: [Bool] = []
        for requested in [CGFloat(427), 570, 427, 570, 427] {
            results.append(evidence.beginMinimumProbe(orientation: .horizontal, requested: requested, floor: 1))
            evidence.minSize.width = 574
        }
        XCTAssertEqual(results, [true, true, false, false, false])
        XCTAssertEqual(evidence.probedTarget.width, 570)
    }
}

@MainActor
final class ObservedMinimumProbeTests: XCTestCase {
    func testAWindowThatAcceptsTheProbeLearnsItsSmallerMinimum() throws {
        let fixture = try makeFixture()
        let manager = fixture.controller.workspaceManager
        XCTAssertTrue(manager.setObservedSizeEvidence(
            ObservedSizeEvidence(minSize: CGSize(width: 701, height: 1)),
            for: fixture.token
        ))

        fixture.controller.probeObservedMinimum(for: fixture.token, orientation: .horizontal, requested: 427)

        XCTAssertEqual(manager.observedSizeEvidence(for: fixture.token)?.minSize.width, 1)
        fixture.controller.adoptObservedMinimumAfterStableSizeClamp(
            clampResult(
                fixture,
                target: CGRect(x: 20, y: 30, width: 427, height: 300),
                observed: CGRect(x: 20, y: 30, width: 501, height: 300)
            )
        )
        XCTAssertEqual(manager.observedSizeEvidence(for: fixture.token)?.minSize.width, 501)
    }

    func testAWindowThatRefusesTheProbeKeepsItsMinimumWithoutAnotherProbe() throws {
        let fixture = try makeFixture()
        let manager = fixture.controller.workspaceManager
        XCTAssertTrue(manager.setObservedSizeEvidence(
            ObservedSizeEvidence(minSize: CGSize(width: 701, height: 1)),
            for: fixture.token
        ))

        fixture.controller.probeObservedMinimum(for: fixture.token, orientation: .horizontal, requested: 427)
        fixture.controller.adoptObservedMinimumAfterStableSizeClamp(
            clampResult(
                fixture,
                target: CGRect(x: 20, y: 30, width: 427, height: 300),
                observed: CGRect(x: 20, y: 30, width: 701, height: 300)
            )
        )
        XCTAssertEqual(manager.observedSizeEvidence(for: fixture.token)?.minSize.width, 701)
        let settledSeq = manager.worldSeq

        fixture.controller.probeObservedMinimum(for: fixture.token, orientation: .horizontal, requested: 427)

        XCTAssertEqual(manager.observedSizeEvidence(for: fixture.token)?.minSize.width, 701)
        XCTAssertEqual(manager.worldSeq, settledSeq)
    }

    func testNoProbeRunsForAWindowWithoutLearnedEvidence() throws {
        let fixture = try makeFixture()
        let manager = fixture.controller.workspaceManager
        let initialSeq = manager.worldSeq

        fixture.controller.probeObservedMinimum(for: fixture.token, orientation: .horizontal, requested: 427)

        XCTAssertNil(manager.observedSizeEvidence(for: fixture.token))
        XCTAssertEqual(manager.worldSeq, initialSeq)
    }

    private struct Fixture {
        let controller: WMController
        let workspaceId: WorkspaceDescriptor.ID
        let token: WindowToken
        let window: AXWindowRef
    }

    private func makeFixture() throws -> Fixture {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMObservedMinimumProbeTests")
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let token = WindowToken(pid: 467_791, windowId: 467_891)
        let window = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        return Fixture(controller: controller, workspaceId: workspaceId, token: token, window: window)
    }

    private func clampResult(_ fixture: Fixture, target: CGRect, observed: CGRect) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: 1,
            pid: fixture.token.pid,
            windowId: fixture.token.windowId,
            expectedWindow: fixture.window,
            targetFrame: target,
            currentFrameHint: nil,
            writeResult: AXFrameWriteResult(
                observedFrame: observed,
                writeOrder: .sizeThenPosition,
                sizeError: .success,
                positionError: .success,
                failureReason: .verificationMismatch
            )
        )
    }
}
