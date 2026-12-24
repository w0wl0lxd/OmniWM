// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class AXLifecycleIntakeRegressionTests: XCTestCase {
    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-03

    func testPendingLifecycleDestructionWithNilIdentityAXRefDoesNotCrash() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "LifecycleNilAXRef")
        defer {
            controller.axEventHandler.cleanup()
            controller.layoutRefreshController.resetState()
        }
        let workspace = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let token = WindowToken(pid: 998_110, windowId: 998_210)
        _ = WindowAdmissionTestSupport.track(token, in: workspace, controller: controller)
        let handle = controller.workspaceManager.handle(for: token)
        let handler = controller.axEventHandler

        handler.lifecycleQueries.pending.append(
            AXEventHandler.LifecycleQuery(
                sequence: 1,
                windowId: UInt32(token.windowId),
                kind: .closed,
                destructionIdentity: AXEventHandler.LifecycleIdentity(
                    handle: handle,
                    token: token,
                    axRef: nil,
                    retryGeneration: nil,
                    hiddenState: nil
                )
            )
        )
        XCTAssertFalse(handler.hasPendingLifecycleDestruction(token))
    }

    func testLifecycleObservationWhenCurrentGainsAXRefDoesNotCrash() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "LifecycleObserveNilAXRef")
        defer {
            controller.axEventHandler.cleanup()
            controller.layoutRefreshController.resetState()
        }
        let workspace = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let token = WindowToken(pid: 998_111, windowId: 998_211)
        let windowId = UInt32(token.windowId)
        let handler = controller.axEventHandler
        let gate = LifecycleQueryGate()
        defer { gate.resume() }
        let started = expectation(description: "lifecycle query started")

        handler.lifecycleQueries.query = { _ in
            started.fulfill()
            return await gate.wait()
        }

        handler.enqueueLifecycleQuery(windowId: windowId, kind: .orderChanged)
        let task = try XCTUnwrap(handler.lifecycleQueries.task)
        await fulfillment(of: [started], timeout: failureBound)

        _ = WindowAdmissionTestSupport.track(token, in: workspace, controller: controller)
        gate.resume(nil)
        await task.value

        XCTAssertNotNil(controller.workspaceManager.entry(for: token))
    }

    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-17

    func testResolveTrackedTokenForDestructionMatchesCrossPidAliasedWindow() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "CrossPidDestruction")
        defer {
            controller.axEventHandler.cleanup()
            controller.layoutRefreshController.resetState()
        }
        let workspace = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let hostPid: pid_t = 998_112
        let helperPid: pid_t = 998_113
        let windowId = 998_212
        let hostToken = WindowToken(pid: hostPid, windowId: windowId)
        _ = WindowAdmissionTestSupport.track(hostToken, in: workspace, controller: controller)

        let handler = controller.axEventHandler
        handler.updateIdentityAliases([
            windowId: FullRescanWindowIdentityAliases(
                pids: [hostPid, helperPid],
                axRefs: [AXWindowRef(element: AXUIElementCreateApplication(helperPid), windowId: windowId)]
            )
        ])

        let helperInfo = WindowServerInfo(
            id: UInt32(windowId),
            pid: helperPid,
            level: 0,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        let resolution = WindowServerIdentityResolution(windowId: UInt32(windowId), info: helperInfo)
        let resolved = handler.resolveTrackedTokenForDestruction(
            UInt32(windowId),
            pidHint: nil,
            identityResolution: resolution
        )
        XCTAssertEqual(resolved, hostToken)

        let unrelatedInfo = WindowServerInfo(
            id: UInt32(windowId),
            pid: 998_999,
            level: 0,
            frame: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        let unrelatedResolved = handler.resolveTrackedTokenForDestruction(
            UInt32(windowId),
            pidHint: nil,
            identityResolution: WindowServerIdentityResolution(windowId: UInt32(windowId), info: unrelatedInfo)
        )
        XCTAssertNil(unrelatedResolved)
    }

    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-16

    func testFactResolverAppliesBoundedMessagingTimeoutsForFocusAndConstraints() {
        let pid: pid_t = 998_114
        let windowElement = AXUIElementCreateApplication(pid)
        let windowRef = AXWindowRef(element: windowElement, windowId: 998_214)

        var focusTimeouts: [(element: AXUIElement, timeout: Float)] = []
        let fact = FactResolver.readFocusedWindowFact(
            pid: pid,
            setTimeout: { element, timeout in
                focusTimeouts.append((element, timeout))
                return .success
            },
            copyFocusedWindow: { _ in (.success, windowElement) },
            makeRef: { _ in windowRef },
            readRoleAndSubrole: { _ in (kAXWindowRole as String, kAXStandardWindowSubrole as String) },
            readFullscreen: { _, _ in false }
        )

        XCTAssertEqual(fact?.axRef.windowId, windowRef.windowId)
        XCTAssertEqual(focusTimeouts.count, 4)
        XCTAssertEqual(focusTimeouts[0].timeout, AXWindowService.synchronousReadMessagingTimeout)
        XCTAssertEqual(focusTimeouts[1].timeout, AXWindowService.synchronousReadMessagingTimeout)
        XCTAssertEqual(focusTimeouts[2].timeout, 0)
        XCTAssertEqual(focusTimeouts[3].timeout, 0)

        var constraintTimeouts: [Float] = []
        _ = FactResolver.readWindowConstraints(
            windowRef,
            setTimeout: { _, timeout in
                constraintTimeouts.append(timeout)
                return .success
            },
            readConstraints: { _ in .unconstrained }
        )
        XCTAssertEqual(constraintTimeouts, [AXWindowService.synchronousReadMessagingTimeout, 0])
    }

    func testFailedConstraintReadKeepsKnownConstraintsWithoutRelayout() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "FailedConstraintRead")
        defer { controller.layoutRefreshController.resetState() }
        let manager = controller.workspaceManager
        let workspace = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        let token = WindowToken(pid: 998_115, windowId: 998_215)
        let axRef = WindowAdmissionTestSupport.track(token, in: workspace, controller: controller)
        let known = WindowSizeConstraints(
            minSize: CGSize(width: 500, height: 400),
            maxSize: .zero,
            isFixed: false
        )
        manager.setCachedConstraints(known, for: token)
        let refreshWasQueued = controller.layoutRefreshController.isRefreshQueued
        let sequence = manager.worldSeq

        for answer in [nil, known] {
            let constraints = FactResolver.readWindowConstraints(
                axRef,
                setTimeout: { _, _ in .success },
                readConstraints: { _ in answer }
            )
            XCTAssertEqual(constraints, answer)
            controller.layoutRefreshController.applyResolvedConstraints(
                WindowConstraintsFact(token: token, constraints: constraints)
            )

            XCTAssertEqual(manager.cachedConstraints(for: token), known)
            XCTAssertTrue(manager.isSeqEpochCurrent(sequence, domains: .layout))
            XCTAssertEqual(controller.layoutRefreshController.isRefreshQueued, refreshWasQueued)
        }
    }

    func testFactResolverImmediateStopExitsSharedThreadWithoutLeaking() async throws {
        for _ in 0 ..< 10 {
            let resolver = FactResolver()
            let thread = resolver.sharedResolverThread()
            resolver.stop()

            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !thread.isFinished, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(thread.isFinished, "FactResolver thread leaked after immediate stop()")
        }
    }

    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-20

    func testPinnedAXWindowRefValidatesPidAndUnpinsOnAppTerminationCleanup() {
        let windowId: UInt32 = 998_220
        let ownerPid: pid_t = 998_120
        let otherPid: pid_t = 998_121
        let ownerElement = AXUIElementCreateApplication(ownerPid)
        defer { AXWindowService.unpinAXElement(for: windowId) }

        AXWindowService.pinAXElement(ownerElement, for: windowId)

        var resolveCalls = 0
        let wrongPidRef = AXWindowService.pinnedAXWindowRef(for: windowId, pid: otherPid) { _ in
            resolveCalls += 1
            return (.success, windowId)
        }
        XCTAssertNil(wrongPidRef)
        XCTAssertEqual(resolveCalls, 0)
        XCTAssertTrue(AXWindowService.hasPinnedAXElement(for: windowId))

        let ownerRef = AXWindowService.pinnedAXWindowRef(for: windowId, pid: ownerPid) { _ in
            resolveCalls += 1
            return (.success, windowId)
        }
        XCTAssertEqual(ownerRef?.windowId, Int(windowId))
        XCTAssertEqual(resolveCalls, 1)

        let survivorWindowId: UInt32 = 998_221
        let survivorElement = AXUIElementCreateApplication(otherPid)
        defer { AXWindowService.unpinAXElement(for: survivorWindowId) }
        AXWindowService.pinAXElement(survivorElement, for: survivorWindowId)

        AXWindowService.unpinAXElements(forPid: ownerPid)
        XCTAssertFalse(AXWindowService.hasPinnedAXElement(for: windowId))
        XCTAssertTrue(AXWindowService.hasPinnedAXElement(for: survivorWindowId))

        AXWindowService.clearPinnedAXElements()
        XCTAssertFalse(AXWindowService.hasPinnedAXElement(for: survivorWindowId))
    }
}
