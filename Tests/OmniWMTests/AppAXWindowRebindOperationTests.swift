// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

private final class RebindTestApplication: NSRunningApplication, @unchecked Sendable {
    override var processIdentifier: pid_t {
        -1
    }

    override var activationPolicy: NSApplication.ActivationPolicy {
        .regular
    }

    override var isTerminated: Bool {
        false
    }

    override var bundleIdentifier: String? {
        "test.rebind"
    }

    override var localizedName: String? {
        "Rebind Test"
    }
}

final class AppAXWindowRebindOperationTests: XCTestCase {
    private enum Interposition: CaseIterable {
        case none
        case destinationReused
        case elementClaimedElsewhere
    }

    func testPreparedRebindPreservesNewerDestinationAndForeignElementClaims() throws {
        for interposition in Interposition.allCases {
            let pid: pid_t = 991_430
            let oldWindow = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: 991_431)
            let newWindow = AXWindowRef(element: AXUIElementCreateApplication(pid + 1), windowId: 991_432)
            let interposedElement = AXUIElementCreateApplication(pid + 2)
            let claimantId = 991_433

            try $appThreadToken.withValue(AppThreadToken(pid: pid)) {
                let state = AppAXWindowOperationState(
                    windows: ThreadGuardedValue([oldWindow.windowId: oldWindow.element]),
                    windowBindingEpoch: LockedGenerationEpoch(),
                    axObserver: ThreadGuardedValue(nil),
                    subscribedWindows: ThreadGuardedValue([:]),
                    pendingNotificationRemovals: ThreadGuardedValue([])
                )
                defer {
                    state.windows.destroy()
                    state.axObserver.destroy()
                    state.subscribedWindows.destroy()
                    state.pendingNotificationRemovals.destroy()
                }
                let binding = try XCTUnwrap(AppAXWindowRebindPreparation(
                    oldWindowId: oldWindow.windowId,
                    newWindow: newWindow,
                    timeoutSeconds: 0.5,
                    state: state
                ).perform(job: RunLoopJob()))
                XCTAssertFalse(binding.hasLifecycleObserver)
                XCTAssertNil(binding.destinationWindowElement)
                XCTAssertNil(binding.destinationSubscription)
                XCTAssertNil(state.windows[newWindow.windowId])

                switch interposition {
                case .none:
                    break
                case .destinationReused:
                    state.windows[newWindow.windowId] = interposedElement
                case .elementClaimedElsewhere:
                    state.windows[claimantId] = newWindow.element
                }

                let committed = try AppAXWindowRebindCommitOperation(
                    oldWindow: oldWindow,
                    newWindow: newWindow,
                    binding: binding,
                    retireOldWindowState: true,
                    state: state
                ).perform(job: RunLoopJob())

                XCTAssertTrue(state.subscribedWindows.value.isEmpty)
                XCTAssertTrue(state.pendingNotificationRemovals.value.isEmpty)
                switch interposition {
                case .none:
                    XCTAssertTrue(committed)
                    XCTAssertEqual(Set(state.windows.value.keys), [newWindow.windowId])
                    XCTAssertNil(state.windows[oldWindow.windowId])
                    XCTAssertTrue(state.windows[newWindow.windowId].map { CFEqual($0, newWindow.element) } == true)
                case .destinationReused:
                    XCTAssertFalse(committed)
                    XCTAssertEqual(Set(state.windows.value.keys), [oldWindow.windowId, newWindow.windowId])
                    XCTAssertTrue(state.windows[oldWindow.windowId].map { CFEqual($0, oldWindow.element) } == true)
                    XCTAssertTrue(state.windows[newWindow.windowId].map { CFEqual($0, interposedElement) } == true)
                case .elementClaimedElsewhere:
                    XCTAssertFalse(committed)
                    XCTAssertEqual(Set(state.windows.value.keys), [oldWindow.windowId, claimantId])
                    XCTAssertTrue(state.windows[oldWindow.windowId].map { CFEqual($0, oldWindow.element) } == true)
                    XCTAssertTrue(state.windows[claimantId].map { CFEqual($0, newWindow.element) } == true)
                    XCTAssertNil(state.windows[newWindow.windowId])
                }
            }
        }
    }

    @MainActor
    func testFinalizeWindowRebindRollsBackDestinationStateWhenOldContextCleanupFails() async throws {
        let manager = AXManager()
        defer { manager.cleanup() }
        let app = RebindTestApplication()
        let oldPID: pid_t = 991_510
        let newPID: pid_t = 991_520

        let createdOldContext = try await AppAXContextRegistry.getOrCreate(app, pid: oldPID)
        let oldContext = try XCTUnwrap(createdOldContext)
        let createdDestinationContext = try await AppAXContextRegistry.getOrCreate(app, pid: newPID)
        let destinationContext = try XCTUnwrap(createdDestinationContext)
        defer {
            oldContext.destroy()
            destinationContext.destroy()
        }

        let oldWindowRef = AXWindowRef(element: AXUIElementCreateApplication(oldPID), windowId: 991_511)
        let newWindowRef = AXWindowRef(element: AXUIElementCreateApplication(newPID), windowId: 991_521)
        let oldIdentity = AXManagedWindowIdentity(
            token: WindowToken(pid: oldPID, windowId: oldWindowRef.windowId),
            axRef: oldWindowRef
        )
        let newIdentity = AXManagedWindowIdentity(
            token: WindowToken(pid: newPID, windowId: newWindowRef.windowId),
            axRef: newWindowRef
        )

        let acknowledgement = AXManagedWindowRebindAcknowledgement(
            oldPID: oldPID,
            oldContext: oldContext,
            oldCallbackGeneration: oldContext.callbackGeneration,
            destinationContext: destinationContext,
            destinationCallbackGeneration: destinationContext.callbackGeneration,
            destinationBinding: AppAXWindowRebindBinding(
                destinationWindowElement: nil,
                destinationSubscription: nil,
                stagedSubscription: nil,
                newlyInstalledNotifications: [],
                requiresRetag: false,
                hasLifecycleObserver: false
            )
        )

        let oldThread = try XCTUnwrap(oldContext.axThread)
        let oldThreadGate = DispatchSemaphore(value: 0)
        let oldThreadBlocked = expectation(description: "old context thread blocked")
        oldThread.runInLoopAsync { _ in
            oldThreadBlocked.fulfill()
            oldThreadGate.wait()
        }
        await fulfillment(of: [oldThreadBlocked], timeout: failureBound)

        let finalized = await manager.finalizeWindowRebindContextState(
            from: oldIdentity,
            to: newIdentity,
            acknowledgement: acknowledgement
        )
        oldThreadGate.signal()

        XCTAssertFalse(finalized)

        let removalAfterRollback = try await destinationContext.removeWindowStateAsync(
            expectedWindow: newWindowRef
        )
        XCTAssertFalse(removalAfterRollback.removedCachedWindow)
        XCTAssertFalse(removalAfterRollback.removedSubscription)
    }
}
