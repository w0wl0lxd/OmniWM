// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NativeFullscreenFocusDeferralTests: XCTestCase {
    private static let boundaryStep: Duration = .nanoseconds(1)
    private let display = NiriGatherFixture.monitor(displayId: 1)

    private struct Scene {
        let base: NiriGatherFixture
        let desktop: WorkspaceDescriptor.ID
        let fullscreen: WorkspaceDescriptor.ID
        let source: WindowToken
        let target: WindowToken
        var topology: SpaceTopology
        var now: ContinuousClock.Instant
    }

    private func focus(_ window: Int, on name: String, in base: NiriGatherFixture) throws {
        let workspaceId = base.workspace(name)
        let monitor = try XCTUnwrap(base.manager.monitorId(for: workspaceId))
        base.select(window, in: workspaceId)
        _ = base.manager.confirmManagedFocus(
            base.token(window), in: workspaceId, onMonitor: monitor, activateWorkspaceOnMonitor: false
        )
        XCTAssertEqual(base.manager.nativeManagedFocusToken, base.token(window))
    }

    private func activation(of window: Int, in base: NiriGatherFixture) -> [String] {
        let token = base.token(window)
        return ["activateApp \(token.pid)", "focusSpecificWindow \(token.windowId)", "raiseWindow"]
    }

    // Window 1 is on the desktop workspace "1". Window 2 owns the suspended fullscreen Space on workspace "2".
    // The source window had its focus intent confirmed, so a return to the fullscreen workspace is a fast return.
    private func scene() async throws -> Scene {
        let base = try NiriGatherFixture(
            prefix: "fullscreen-deferral",
            monitors: [display],
            workspaces: ["1", "2"].map { .init(name: $0, monitor: display) }
        )
        let (one, two) = (base.workspace("1"), base.workspace("2"))
        base.add([1], to: one)
        base.add([2], to: two)
        XCTAssertTrue(base.manager.setActiveWorkspace(two, on: display.id))
        try focus(2, on: "2", in: base)
        XCTAssertTrue(base.manager.requestNativeFullscreenEnter(base.token(2), in: two))
        XCTAssertTrue(base.manager.markNativeFullscreenSuspended(base.token(2)))
        XCTAssertTrue(base.manager.setActiveWorkspace(one, on: display.id))
        try focus(1, on: "1", in: base)
        XCTAssertTrue(base.manager.showsNativeFullscreenPlaceholder(for: base.token(2)))
        let (source, target) = (base.token(1), base.token(2))
        let topology = SpaceTopology(
            displays: [.init(displayIdentifier: "display", spaceIds: [1, 2], currentSpaceId: 2)],
            activeSpaceId: 2,
            fullscreenSpaceIds: [2],
            windowSpace: [source.windowId: 1, target.windowId: 2]
        )
        base.manager.commitSpaceTopology(topology)
        let controller = base.controller
        let now = controller.intentLedger.clock()
        controller.intentLedger.clock = { now }
        _ = controller.intentLedger.beginManagedRequest(token: source, workspaceId: one)
        XCTAssertNotNil(controller.intentLedger.confirmManagedRequest(token: source, source: .focusedWindowChanged))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        return Scene(
            base: base, desktop: one, fullscreen: two, source: source, target: target, topology: topology, now: now
        )
    }

    func testAFastReturnWaitsForTheSpaceItJustLeft() async throws {
        let scene = try await scene()
        let (base, controller) = (scene.base, scene.base.controller)
        let before = base.focusRecorder.operations.count

        controller.focusWindow(scene.target)

        let pending = try XCTUnwrap(controller.deferredNativeFullscreenFocus)
        XCTAssertEqual(pending.source, scene.source)
        XCTAssertEqual(pending.space, 2)
        XCTAssertFalse(pending.hasResumed)
        XCTAssertEqual(base.manager.externalFocusToken, scene.target)
        XCTAssertEqual(Array(base.focusRecorder.operations.dropFirst(before)), [])
    }

    func testAReturnAfterTheLateEchoWindowIsNotDeferred() async throws {
        var scene = try await scene()
        let (base, controller) = (scene.base, scene.base.controller)
        scene.now += IntentLedger.lateEchoWindow + Self.boundaryStep
        let now = scene.now
        controller.intentLedger.clock = { now }

        controller.focusWindow(scene.target)

        XCTAssertNil(controller.deferredNativeFullscreenFocus)
        XCTAssertEqual(base.manager.externalFocusToken, scene.target)
    }

    func testAReturnToAWindowWithoutAFullscreenSpaceIsNotDeferred() async throws {
        let scene = try await scene()
        let controller = scene.base.controller
        var topology = scene.topology
        topology.fullscreenSpaceIds = []
        scene.base.manager.commitSpaceTopology(topology)

        XCTAssertFalse(controller.deferNativeFullscreenFocus(scene.target, leaving: scene.source))
        XCTAssertNil(controller.deferredNativeFullscreenFocus)
    }

    func testTheSourceEchoFrontsTheFullscreenWindowOnceTheSpaceIsLeft() async throws {
        var scene = try await scene()
        let (base, controller) = (scene.base, scene.base.controller)
        let before = base.focusRecorder.operations.count
        controller.focusWindow(scene.target)
        XCTAssertNotNil(controller.deferredNativeFullscreenFocus)
        XCTAssertTrue(base.manager.setActiveWorkspace(scene.fullscreen, on: display.id))

        scene.topology.displays[0].currentSpaceId = 1
        scene.topology.activeSpaceId = 1
        base.manager.commitSpaceTopology(scene.topology)
        let sourceAX = try XCTUnwrap(base.manager.entry(for: scene.source)?.axRef)
        controller.hasStartedServices = true
        defer { controller.hasStartedServices = false }
        controller.axEventHandler.handleActivationFactsResolved(
            ActivationFacts(
                pid: scene.source.pid,
                source: .focusedWindowChanged,
                origin: .external,
                observationGeneration: 0,
                requestedAtSeq: base.manager.worldSeq,
                focusedWindow: .init(axRef: sourceAX, isFullscreen: false, isSystemModalSurface: false)
            )
        )

        XCTAssertEqual(Array(base.focusRecorder.operations.dropFirst(before)), activation(of: 2, in: base))
        XCTAssertEqual(controller.deferredNativeFullscreenFocus?.hasResumed, true)
        XCTAssertEqual(base.manager.externalFocusToken, scene.target)
    }

    func testTheSpaceInventoryFrontsTheFullscreenWindowOnce() async throws {
        var scene = try await scene()
        let (base, controller) = (scene.base, scene.base.controller)
        let before = base.focusRecorder.operations.count
        controller.focusWindow(scene.target)
        XCTAssertNotNil(controller.deferredNativeFullscreenFocus)
        XCTAssertTrue(base.manager.setActiveWorkspace(scene.fullscreen, on: display.id))
        let fullscreenSample = try XCTUnwrap(NativeSpaceTopologySample(topology: scene.topology))

        scene.topology.displays[0].currentSpaceId = 1
        scene.topology.activeSpaceId = 1
        let desktopSample = try XCTUnwrap(NativeSpaceTopologySample(topology: scene.topology))
        let inventory = controller.serviceLifecycleManager.topologyInventory
        let expected = activation(of: 2, in: base)
        let fronted = expectation(description: "The deferred fullscreen window is fronted")
        base.focusRecorder.onChange = {
            if Array(base.focusRecorder.operations.dropFirst(before)) == expected { fronted.fulfill() }
        }
        defer { base.focusRecorder.onChange = nil }
        var reads = 0
        inventory.sleeper = { _ in }
        inventory.sampleProvider = {
            reads += 1
            return reads == 1 ? fullscreenSample : desktopSample
        }
        defer { inventory.cancel() }
        inventory.schedule(reason: .activeSpaceChanged, baseline: scene.topology)
        await fulfillment(of: [fronted], timeout: failureBound)

        XCTAssertEqual(Array(base.focusRecorder.operations.dropFirst(before)), expected)
        XCTAssertEqual(base.manager.externalFocusToken, scene.target)
    }

    func testStoppingServicesClearsAPendingReturn() async throws {
        let scene = try await scene()
        let controller = scene.base.controller
        controller.focusWindow(scene.target)
        XCTAssertNotNil(controller.deferredNativeFullscreenFocus)

        controller.serviceLifecycleManager.stopServices(retainingAXWorkers: false)

        XCTAssertNil(controller.deferredNativeFullscreenFocus)
    }
}
