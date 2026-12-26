// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class WorldStoreStateMaintenanceTests: XCTestCase {
    func testEmptyDomainInvalidationDoesNotBumpWorldSequence() {
        let world = WorldStore()
        let workspaceId = WorkspaceDescriptor.ID()
        let initialSeq = world.seq

        world.noteInvalidation(workspaceId: workspaceId, domains: [])
        world.noteInvalidation(workspaceId: nil, domains: [])
        world.noteInvalidation(workspaceIds: [workspaceId], domains: [])

        XCTAssertEqual(world.seq, initialSeq)
        XCTAssertEqual(world.invalidationMarks(for: workspaceId), InvalidationMarks())
    }

    func testOnlyInventoryPreservingInvalidationsKeepTheInventoryCurrent() {
        let world = WorldStore()
        let workspaceId = WorkspaceDescriptor.ID()
        let start = world.seq

        world.noteInvalidation(workspaceId: workspaceId, domains: .focus)
        world.noteInvalidation(
            workspaceId: workspaceId,
            domains: [.workspace, .layout],
            preservesInventory: true
        )
        world.noteInvalidation(workspaceIds: [workspaceId], domains: .layout, preservesInventory: true)
        XCTAssertFalse(world.isSeqEpochCurrent(start, domains: .layoutCommit))
        XCTAssertTrue(world.isInventoryCurrent(since: start))

        world.noteInvalidation(workspaceId: workspaceId, domains: .layout)
        XCTAssertFalse(world.isInventoryCurrent(since: start))

        let afterLayout = world.seq
        world.noteInvalidation(workspaceIds: [workspaceId], domains: .fullscreen)
        XCTAssertFalse(world.isInventoryCurrent(since: afterLayout))
    }

    func testLayoutOperationsPreserveInventoryButManualOverridesDoNot() throws {
        let controller = WindowAdmissionTestSupport.controller()
        defer { controller.layoutRefreshController.resetState() }
        let manager = controller.workspaceManager
        let workspaceId = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        let token = WindowToken(pid: 2_147_483_494, windowId: 72_396)
        _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)

        let beforeColumnMove = manager.worldSeq
        manager.recordLayoutOperation(.columnMoved, in: workspaceId)
        XCTAssertFalse(manager.isSeqEpochCurrent(beforeColumnMove, domains: .layoutCommit))
        XCTAssertTrue(manager.isInventoryCurrent(since: beforeColumnMove))

        manager.setManualLayoutOverride(.forceFloat, for: token)
        XCTAssertFalse(manager.isInventoryCurrent(since: beforeColumnMove))
    }

    func testScratchpadIndexedLookupAndRekeyMaintainConsistentSlots() throws {
        let world = WorldStore()
        let firstToken = WindowToken(pid: 90, windowId: 101)
        let secondToken = WindowToken(pid: 90, windowId: 102)
        let rekeyedToken = WindowToken(pid: 90, windowId: 103)
        let slot1 = try XCTUnwrap(ScratchpadIndex(1))
        let slot2 = try XCTUnwrap(ScratchpadIndex(2))

        commit(.scratchpadMembershipChanged(token: firstToken, index: slot1, source: .workspaceManager), in: world)
        commit(.scratchpadMembershipChanged(token: secondToken, index: slot2, source: .workspaceManager), in: world)
        XCTAssertEqual(world.scratchpadIndex(for: firstToken), slot1)
        XCTAssertEqual(world.scratchpadIndex(for: secondToken), slot2)

        commit(.scratchpadMembershipChanged(token: firstToken, index: slot2, source: .workspaceManager), in: world)
        XCTAssertEqual(world.scratchpadIndex(for: firstToken), slot2)
        XCTAssertNil(world.scratchpads.membersBySlot[slot1])

        let workspaceId = WorkspaceDescriptor.ID()
        admit(firstToken, in: workspaceId, mode: .floating, world: world)
        commit(
            .windowRekeyed(
                from: firstToken,
                to: rekeyedToken,
                workspaceId: workspaceId,
                monitorId: nil,
                reason: .manualRekey,
                newAXRef: makeAXRef(rekeyedToken),
                managedReplacementMetadata: nil,
                source: .workspaceManager
            ),
            in: world
        )
        XCTAssertNil(world.scratchpadIndex(for: firstToken))
        XCTAssertEqual(world.scratchpadIndex(for: rekeyedToken), slot2)

        commit(.scratchpadMembershipChanged(token: rekeyedToken, index: nil, source: .workspaceManager), in: world)
        XCTAssertNil(world.scratchpadIndex(for: rekeyedToken))
        XCTAssertEqual(world.scratchpadIndex(for: secondToken), slot2)
    }

    func testProjectionExclusionsClearStaleTokensOnWorkspaceMoveModeChangeAndRemoval() {
        let world = WorldStore()
        let niriEngine = NiriLayoutEngine()
        _ = world.installNiriEngine(niriEngine, monitors: [])

        let sourceWorkspace = WorkspaceDescriptor.ID()
        let destinationWorkspace = WorkspaceDescriptor.ID()
        let token = WindowToken(pid: 120, windowId: 200)

        commit(
            .hiddenApplicationsChanged(
                pids: [token.pid],
                affectedWorkspaceIds: [sourceWorkspace],
                source: .workspaceManager
            ),
            in: world
        )
        admit(token, in: sourceWorkspace, mode: .tiling, world: world)
        XCTAssertEqual(niriEngine.projectionExclusions(in: sourceWorkspace), [token])

        commit(
            .workspaceAssigned(
                token: token,
                from: sourceWorkspace,
                to: destinationWorkspace,
                monitorId: nil,
                source: .workspaceManager
            ),
            in: world
        )
        XCTAssertTrue(niriEngine.projectionExclusions(in: sourceWorkspace).isEmpty)
        XCTAssertEqual(niriEngine.projectionExclusions(in: destinationWorkspace), [token])

        setMode(.floating, for: token, in: destinationWorkspace, world: world)
        XCTAssertTrue(niriEngine.projectionExclusions(in: destinationWorkspace).isEmpty)

        setMode(.tiling, for: token, in: destinationWorkspace, world: world)
        XCTAssertEqual(niriEngine.projectionExclusions(in: destinationWorkspace), [token])

        commit(.windowRemoved(token: token, workspaceId: destinationWorkspace, source: .workspaceManager), in: world)
        XCTAssertTrue(niriEngine.projectionExclusions(in: destinationWorkspace).isEmpty)
    }

    private func setMode(
        _ mode: TrackedWindowMode,
        for token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        world: WorldStore
    ) {
        commit(
            .windowModeChanged(
                token: token,
                workspaceId: workspaceId,
                monitorId: nil,
                mode: mode,
                source: .workspaceManager
            ),
            in: world
        )
    }

    private func admit(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        world: WorldStore
    ) {
        commit(
            .windowAdmitted(
                token: token,
                workspaceId: workspaceId,
                monitorId: nil,
                mode: mode,
                axRef: makeAXRef(token),
                ruleEffects: .none,
                admissionHints: .none,
                lifetimeAuthority: .axTopLevelInventory,
                adoptNativeFocus: false,
                managedReplacementMetadata: nil,
                source: .workspaceManager
            ),
            in: world
        )
    }

    private func makeAXRef(_ token: WindowToken) -> AXWindowRef {
        AXWindowRef(
            element: AXUIElementCreateApplication(token.pid),
            windowId: token.windowId
        )
    }

    private func commit(_ event: WMEvent, in world: WorldStore) {
        _ = world.commit(
            event,
            monitors: [],
            snapshot: { Self.snapshot(world: world) },
            resolvePlan: { plan, token, _ in
                if let token {
                    world.applyWindowState(plan, to: token)
                }
                return plan
            }
        )
    }

    private static func snapshot(world: WorldStore) -> ReconcileSnapshot {
        WorldStoreCommitTests.snapshot(
            focus: world.focus,
            windows: world.windows.allEntries().map {
                ReconcileWindowSnapshot(
                    token: $0.token,
                    workspaceId: $0.workspaceId,
                    mode: $0.mode,
                    lifecyclePhase: $0.lifecyclePhase,
                    observedState: $0.observedState,
                    desiredState: $0.desiredState,
                    restoreWorkspaceId: $0.restoreIntent?.workspaceId,
                    lifetimeAuthority: $0.lifetimeAuthority
                )
            }
        )
    }
}
