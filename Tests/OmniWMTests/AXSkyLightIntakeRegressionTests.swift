// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

private final class ActiveAXTestApplication: NSRunningApplication, @unchecked Sendable {
    override var activationPolicy: NSApplication.ActivationPolicy {
        .regular
    }

    override var isTerminated: Bool {
        false
    }

    override var bundleIdentifier: String? {
        "test.ax-intake-regression"
    }

    override var localizedName: String? {
        "AX Intake Regression"
    }
}

@MainActor
final class AXManagerIntakeRegressionTests: XCTestCase {
    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-11

    func testFilteredFrameTargetsInvokeTerminalObserver() {
        let manager = AXManager()
        defer { manager.cleanup() }
        let hiddenPid: pid_t = 998_101
        let inactivePid: pid_t = 998_102
        let hiddenWindow = AXWindowRef(element: AXUIElementCreateApplication(hiddenPid), windowId: 998_201)
        let inactiveWindow = AXWindowRef(element: AXUIElementCreateApplication(inactivePid), windowId: 998_202)
        let hiddenTarget = AXFrameApplicationTarget(
            pid: hiddenPid,
            window: hiddenWindow,
            frame: CGRect(x: 10, y: 20, width: 400, height: 300)
        )
        let inactiveTarget = AXFrameApplicationTarget(
            pid: inactivePid,
            window: inactiveWindow,
            frame: CGRect(x: 50, y: 60, width: 500, height: 400)
        )

        manager.markAppHidden(hiddenPid)
        manager.markWindowInactive(inactiveWindow.windowId)

        var observed: [AXFrameApplyResult] = []
        manager.applyFramesParallel(
            [hiddenTarget, inactiveTarget],
            terminalObserver: { observed.append($0) }
        )

        XCTAssertEqual(observed.map(\.windowId), [hiddenWindow.windowId, inactiveWindow.windowId])
        XCTAssertEqual(observed.map(\.writeResult.failureReason), [.suppressed, .suppressed])
        XCTAssertTrue(observed.allSatisfy { !$0.writeResult.isVerifiedSuccess })
        XCTAssertFalse(manager.isAwaitingFrameWrite(hiddenWindow.windowId))
        XCTAssertFalse(manager.isAwaitingFrameWrite(inactiveWindow.windowId))
    }

    func testNativeTitleBarDragFilteredTargetInvokesTerminalObserver() {
        let manager = AXManager()
        defer { manager.cleanup() }
        let pid: pid_t = 998_103
        let windowId = 998_203
        let token = WindowToken(pid: pid, windowId: windowId)
        let target = AXFrameApplicationTarget(
            pid: pid,
            window: AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            frame: CGRect(x: 10, y: 20, width: 400, height: 300)
        )

        manager.beginNativeTitleBarDrag(for: token)
        var observed: [AXFrameApplyResult] = []
        manager.applyFramesParallel([target], terminalObserver: { observed.append($0) })

        XCTAssertEqual(observed.count, 1)
        XCTAssertEqual(observed.first?.windowId, windowId)
        XCTAssertEqual(observed.first?.writeResult.failureReason, .suppressed)
        XCTAssertTrue(manager.endNativeTitleBarDrag(for: token))
    }

    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-12

    func testScheduleFrameRetryClearsPendingMapWhenNewWriteAlreadyPending() async {
        let manager = AXManager()
        defer { manager.cleanup() }
        let pid: pid_t = 998_104
        let windowId = 998_204
        let window = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId)
        let retryFrame = CGRect(x: 0, y: 0, width: 500, height: 400)
        let stagedFrame = CGRect(x: 10, y: 10, width: 600, height: 450)

        manager.scheduleFrameRetry(
            AXFrameRetryRequest(
                requestId: 1,
                pid: pid,
                windowId: windowId,
                expectedWindow: window,
                frame: retryFrame,
                currentFrameHint: nil
            )
        )
        XCTAssertNotNil(manager.pendingFrameRetry(for: windowId))

        let staged = manager.stageFrameWrite(
            for: AXFrameApplicationTarget(pid: pid, window: window, frame: stagedFrame)
        )
        XCTAssertNotNil(staged)

        await Task.yield()
        await Task.yield()

        XCTAssertNil(manager.pendingFrameRetry(for: windowId))
        manager.cancelPendingFrameJobs([(pid: pid, windowId: windowId)], reason: "test-clear")
        XCTAssertFalse(manager.isAwaitingFrameWrite(windowId))
        XCTAssertFalse(manager.hasPendingFrameSizeChange(for: windowId, comparedTo: CGSize(width: 100, height: 100)))
    }

    func testScheduleFrameRetryClearsOriginalKeyAfterRekey() async {
        let manager = AXManager()
        defer { manager.cleanup() }
        let pid: pid_t = 998_105
        let oldWindowId = 998_205
        let newWindowId = 998_206
        let window = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: oldWindowId)
        let retryFrame = CGRect(x: 0, y: 0, width: 500, height: 400)

        manager.scheduleFrameRetry(
            AXFrameRetryRequest(
                requestId: 2,
                pid: pid,
                windowId: oldWindowId,
                expectedWindow: window,
                frame: retryFrame,
                currentFrameHint: nil
            )
        )
        manager.frameLedger.rekeyWindowState(oldWindowId: oldWindowId, newWindowId: newWindowId)

        await Task.yield()
        await Task.yield()

        XCTAssertNil(manager.pendingFrameRetry(for: oldWindowId))
        XCTAssertNil(manager.pendingFrameRetry(for: newWindowId))
        XCTAssertFalse(manager.isAwaitingFrameWrite(oldWindowId))
    }

    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-06 & W1-D11-CONCURRENCY-ARC-ENERGY-17

    func testCreateContextHonorsTaskCancellationAndExitsWorkerCleanly() async throws {
        let generation = appAXCallbackGenerationRegistry.currentGeneration
        let task = Task<AppAXContext?, Error> { @MainActor in
            try await AppAXContext.createContext(ActiveAXTestApplication(), pid: 998_106, generation: generation)
        }
        task.cancel()
        do {
            let context = try await task.value
            context?.destroy()
            XCTFail("Expected CancellationError when createContext task is cancelled")
        } catch is CancellationError {
            // Expected
        }

        let drained = expectation(description: "All worker threads exit after shutdownAll")
        AppAXContextRegistry.shutdownAll { drained.fulfill() }
        await fulfillment(of: [drained], timeout: failureBound)
    }

    func testCreateContextDestroysAndExitsWorkerWhenGenerationAdvancesDuringStartup() async throws {
        let staleGeneration = appAXCallbackGenerationRegistry.currentGeneration
        appAXCallbackGenerationRegistry.advance()

        let context = try await AppAXContext.createContext(
            ActiveAXTestApplication(),
            pid: 998_107,
            generation: staleGeneration
        )
        XCTAssertNil(context)

        let drained = expectation(description: "Worker exits after stale generation rejection")
        AppAXContextRegistry.shutdownAll { drained.fulfill() }
        await fulfillment(of: [drained], timeout: failureBound)
    }

    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-07

    func testFrameDrainExecutionAfterShutdownReturnsCancelledWithoutCrashing() async throws {
        let contextValue = try await AppAXContextRegistry.getOrCreate(ActiveAXTestApplication(), pid: 998_108)
        let context = try XCTUnwrap(contextValue)
        let worker = try XCTUnwrap(context.axThread)

        let execution = context.makeFrameDrainExecution(drainId: 1, lane: .ordinary)
        let window = AXWindowRef(element: AXUIElementCreateApplication(context.pid), windowId: 998_208)
        let request = AppAXFrameWriteRequest(
            requestId: 42,
            pid: context.pid,
            windowId: window.windowId,
            expectedWindow: window,
            frame: CGRect(x: 0, y: 0, width: 320, height: 240),
            currentFrameHint: nil,
            components: .all,
            generation: 1,
            verify: true,
            traceRequestId: 0
        )
        let drain = AppAXFrameMailbox.Drain(
            id: 1,
            items: [AppAXFrameMailbox.Item(submissionId: 1, index: 0, request: request, enqueuedAt: nil)]
        )

        let results: [AXFrameApplyResult] = try await worker.runInLoop { _ in
            execution.axApp.destroy()
            return execution.execute(drain, job: RunLoopJob())
        }

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.requestId, 42)
        XCTAssertEqual(results.first?.windowId, window.windowId)
        XCTAssertEqual(results.first?.writeResult.failureReason, .cancelled)

        context.destroy()
        let drained = expectation(description: "Worker exits cleanly after destroyed axApp drain")
        AppAXContextRegistry.shutdownAll { drained.fulfill() }
        await fulfillment(of: [drained], timeout: failureBound)
    }

    func testWindowBindingOperationAfterShutdownThrowsCancellationWithoutCrashing() async throws {
        let contextValue = try await AppAXContextRegistry.getOrCreate(ActiveAXTestApplication(), pid: 998_109)
        let context = try XCTUnwrap(contextValue)
        let worker = try XCTUnwrap(context.axThread)

        let outcome: Bool = try await worker.runInLoop { job in
            let state = AppAXWindowOperationState(
                windows: ThreadGuardedValue([Int: AXUIElement]()),
                windowBindingEpoch: LockedGenerationEpoch(),
                axObserver: ThreadGuardedValue<AXObserver?>(nil),
                subscribedWindows: ThreadGuardedValue([Int: AppAXWindowSubscription]()),
                pendingNotificationRemovals: ThreadGuardedValue([AppAXPendingNotificationRemoval]())
            )
            state.subscribedWindows.destroy()
            state.pendingNotificationRemovals.destroy()
            state.axObserver.destroy()
            state.windows.destroy()
            do {
                _ = try AppAXContext.performWindowBinding(
                    [:],
                    options: AppAXWindowBindingOptions(
                        generation: 0,
                        pruningUnboundState: true,
                        timeoutSeconds: 0.25
                    ),
                    state: state,
                    job: job
                )
                return false
            } catch is CancellationError {
                return true
            }
        }
        XCTAssertTrue(outcome)

        context.destroy()
        let drained = expectation(description: "Worker exits after binding shutdown test")
        AppAXContextRegistry.shutdownAll { drained.fulfill() }
        await fulfillment(of: [drained], timeout: failureBound)
    }

    // MARK: - W1-D04-AX-SKYLIGHT-INTAKE-13

    func testCancelledFrameDrainInvalidatesCachedEnhancedUIState() async throws {
        let pid: pid_t = 998_119
        let contextValue = try await AppAXContextRegistry.getOrCreate(ActiveAXTestApplication(), pid: pid)
        let context = try XCTUnwrap(contextValue)
        let worker = try XCTUnwrap(context.axThread)

        LockedEnhancedUIStateMap.shared.store(true, for: pid)
        XCTAssertEqual(LockedEnhancedUIStateMap.shared.state(for: pid), true)

        let execution = context.makeFrameDrainExecution(drainId: 2, lane: .ordinary)
        let window = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: 998_219)
        let request = AppAXFrameWriteRequest(
            requestId: 43,
            pid: pid,
            windowId: window.windowId,
            expectedWindow: window,
            frame: CGRect(x: 0, y: 0, width: 320, height: 240),
            currentFrameHint: nil,
            components: .all,
            generation: 1,
            verify: true,
            traceRequestId: 0
        )
        let drain = AppAXFrameMailbox.Drain(
            id: 2,
            items: [AppAXFrameMailbox.Item(submissionId: 2, index: 0, request: request, enqueuedAt: nil)]
        )

        let results: [AXFrameApplyResult] = try await worker.runInLoop { _ in
            let cancelledJob = RunLoopJob()
            cancelledJob.cancel()
            return execution.execute(drain, job: cancelledJob)
        }

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.writeResult.failureReason, .cancelled)
        XCTAssertNil(LockedEnhancedUIStateMap.shared.state(for: pid))

        context.destroy()
        let drained = expectation(description: "Worker exits after cancelled enhanced UI invalidation test")
        AppAXContextRegistry.shutdownAll { drained.fulfill() }
        await fulfillment(of: [drained], timeout: failureBound)
    }
}

@MainActor
final class AppAXShutdownRaceRegressionTests: XCTestCase {
    private nonisolated static func makeDestroyedState(
        pid: pid_t
    ) -> (axApp: ThreadGuardedValue<AppAXEnhancedUISession>, state: AppAXWindowOperationState) {
        let axApp = ThreadGuardedValue(AppAXEnhancedUISession(AXUIElementCreateApplication(pid)))
        let state = AppAXWindowOperationState(
            windows: ThreadGuardedValue([Int: AXUIElement]()),
            windowBindingEpoch: LockedGenerationEpoch(),
            axObserver: ThreadGuardedValue<AXObserver?>(nil),
            subscribedWindows: ThreadGuardedValue([Int: AppAXWindowSubscription]()),
            pendingNotificationRemovals: ThreadGuardedValue([AppAXPendingNotificationRemoval]())
        )
        state.subscribedWindows.destroy()
        state.pendingNotificationRemovals.destroy()
        state.axObserver.destroy()
        state.windows.destroy()
        axApp.destroy()
        return (axApp, state)
    }

    private nonisolated static func throwsCancellation(_ operation: () throws -> some Any) -> Bool {
        do {
            _ = try operation()
            return false
        } catch is CancellationError {
            return true
        } catch {
            return false
        }
    }

    func testWindowEnumerationAndCacheAfterShutdownDoNotCrashOrResurrectState() async throws {
        let createdContext = try await AppAXContextRegistry.getOrCreate(ActiveAXTestApplication(), pid: 998_118)
        let context = try XCTUnwrap(createdContext)
        let pid = context.pid
        let worker = try XCTUnwrap(context.axThread)
        let window = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: 998_218)

        let verified: Bool = try await worker.runInLoop { job in
            let (axApp, state) = Self.makeDestroyedState(pid: pid)
            let enumeration = AppAXWindowEnumerationOperation(
                pid: pid,
                axApp: axApp,
                state: state,
                retryRaiseBinding: AppAXRetryRaiseBinding(),
                inspectionContext: AXWindowInspectionContext(appPolicy: .regular, bundleId: nil, includeTitle: false),
                includedWindowIds: nil,
                enumerationCallbackGeneration: 1,
                enumerationBindingGeneration: 0,
                deadline: ProcessInfo.processInfo.systemUptime + 1
            )
            let cancelled = Self.throwsCancellation { try enumeration.perform(job: job) }
            let replaced = AppAXContext.replaceEnumeratedWindowCache(
                with: [window.windowId: window.element],
                windows: state.windows,
                bindingGeneration: 0,
                windowBindingEpoch: state.windowBindingEpoch,
                retryRaiseBinding: AppAXRetryRaiseBinding()
            )
            AppAXContext.appendPendingNotificationRemovals(
                [.init(element: window.element, notification: .destroyed)],
                to: state.pendingNotificationRemovals,
                observerKey: nil
            )
            return cancelled && !replaced
                && state.windows.valueIfExists == nil
                && state.pendingNotificationRemovals.valueIfExists == nil
        }
        XCTAssertTrue(verified)

        context.destroy()
        let drained = expectation(description: "Worker exits after enumeration shutdown test")
        AppAXContextRegistry.shutdownAll { drained.fulfill() }
        await fulfillment(of: [drained], timeout: failureBound)
    }

    func testWindowRebindOperationsAfterShutdownThrowCancellationWithoutCrashing() async throws {
        let createdContext = try await AppAXContextRegistry.getOrCreate(ActiveAXTestApplication(), pid: 998_122)
        let context = try XCTUnwrap(createdContext)
        let pid = context.pid
        let worker = try XCTUnwrap(context.axThread)
        let window = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: 998_222)

        let verified: Bool = try await worker.runInLoop { job in
            let (_, state) = Self.makeDestroyedState(pid: pid)
            let preparation = AppAXWindowRebindPreparation(
                oldWindowId: window.windowId,
                newWindow: window,
                timeoutSeconds: 0.25,
                state: state
            )
            let binding = AppAXWindowRebindBinding(
                destinationWindowElement: nil,
                destinationSubscription: nil,
                stagedSubscription: nil,
                newlyInstalledNotifications: [],
                requiresRetag: false,
                hasLifecycleObserver: false
            )
            let commitOp = AppAXWindowRebindCommitOperation(
                oldWindow: window,
                newWindow: window,
                binding: binding,
                retireOldWindowState: false,
                state: state
            )
            let commit = AppAXWindowRebindCommit(
                oldWindow: window,
                newWindow: window,
                destinationSubscription: nil,
                retireOldWindowState: false,
                binding: binding
            )
            return Self.throwsCancellation { try preparation.perform(job: job) }
                && Self.throwsCancellation { try commitOp.perform(job: job) }
                && Self.throwsCancellation {
                    try AppAXContext.commitWindowRebindCache(
                        commit: commit,
                        windows: state.windows,
                        subscribedWindows: state.subscribedWindows,
                        job: job
                    )
                }
        }
        XCTAssertTrue(verified)

        context.destroy()
        let drained = expectation(description: "Worker exits after rebind shutdown test")
        AppAXContextRegistry.shutdownAll { drained.fulfill() }
        await fulfillment(of: [drained], timeout: failureBound)
    }
}
