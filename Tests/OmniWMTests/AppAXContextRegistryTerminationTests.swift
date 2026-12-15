// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

private final class StubApplication: NSRunningApplication, @unchecked Sendable {
    var stubTerminated: Bool

    init(terminated: Bool) {
        stubTerminated = terminated
        super.init()
    }

    override var activationPolicy: NSApplication.ActivationPolicy {
        .regular
    }

    override var isTerminated: Bool {
        stubTerminated
    }

    override var bundleIdentifier: String? {
        "test.stub"
    }

    override var localizedName: String? {
        "Stub"
    }
}

@MainActor
final class AppAXContextRegistryTerminationTests: XCTestCase {
    func testContextCreatedForAnAppThatTerminatedMidCreationIsNotRegistered() async throws {
        let pid: pid_t = 999_710
        defer { AppAXContextRegistry.contexts[pid]?.destroy() }

        let context = try await AppAXContextRegistry.getOrCreate(StubApplication(terminated: true), pid: pid)

        XCTAssertNil(context)
        XCTAssertNil(AppAXContextRegistry.contexts[pid])
    }

    func testCancelledCallerReturnsImmediatelyWhileSiblingCallerStillAwaitsSharedCreation() async throws {
        let pid: pid_t = 999_711
        let app = StubApplication(terminated: false)
        let originalCreator = AppAXContextRegistry.contextCreator
        var creatorContinuation: CheckedContinuation<AppAXContext?, Error>?
        var creatorCalls = 0
        let creatorStarted = expectation(description: "Context creation started")
        defer {
            creatorContinuation?.resume(returning: nil)
            AppAXContextRegistry.contextCreator = originalCreator
            AppAXContextRegistry.contexts[pid]?.destroy()
        }
        AppAXContextRegistry.contextCreator = { _, _, _ in
            creatorCalls += 1
            creatorStarted.fulfill()
            return try await withCheckedThrowingContinuation { continuation in
                creatorContinuation = continuation
            }
        }

        let firstCaller = Task { @MainActor in
            try await AppAXContextRegistry.getOrCreate(app, pid: pid)
        }
        await fulfillment(of: [creatorStarted], timeout: failureBound)

        let secondCaller = Task { @MainActor in
            try await AppAXContextRegistry.getOrCreate(app, pid: pid)
        }
        await Task.yield()
        XCTAssertEqual(creatorCalls, 1)

        firstCaller.cancel()
        do {
            _ = try await firstCaller.value
            XCTFail("Expected cancelled caller to throw CancellationError")
        } catch is CancellationError {}

        creatorContinuation?.resume(returning: nil)
        creatorContinuation = nil
        let secondResult = try await secondCaller.value
        XCTAssertNil(secondResult)
    }

    func testAppTerminationCancelsMatchingInFlightCreationAndClearsHiddenPIDState() async throws {
        let pid: pid_t = 999_712
        let dyingApp = StubApplication(terminated: false)
        let liveReusedApp = StubApplication(terminated: false)
        let axManager = AXManager()
        let originalCreator = AppAXContextRegistry.contextCreator
        var creatorContinuation: CheckedContinuation<AppAXContext?, Error>?
        let creatorStarted = expectation(description: "In-flight creation started")
        defer {
            creatorContinuation?.resume(returning: nil)
            AppAXContextRegistry.contextCreator = originalCreator
            AppAXContextRegistry.setMacOSAppHidden(false, pid: pid, windowIds: [])
            axManager.markAppShown(pid)
        }

        AppAXContextRegistry.contextCreator = { _, _, _ in
            creatorStarted.fulfill()
            return try await withCheckedThrowingContinuation { continuation in
                creatorContinuation = continuation
            }
        }

        axManager.markAppHidden(pid)
        AppAXContextRegistry.setMacOSAppHidden(true, pid: pid, windowIds: [])
        let waiter = Task { @MainActor in
            try await AppAXContextRegistry.getOrCreate(dyingApp, pid: pid)
        }
        await fulfillment(of: [creatorStarted], timeout: failureBound)

        // A stale termination for a different app must not tear down a live in-flight creation.
        axManager.handleApplicationTerminated(liveReusedApp, pid: pid)
        XCTAssertTrue(axManager.macOSHiddenAppPIDs.contains(pid))
        XCTAssertTrue(AppAXContextRegistry.isMacOSAppHidden(pid: pid))

        // Terminating the matching app cancels in-flight creation and clears hidden PID state.
        dyingApp.stubTerminated = true
        axManager.handleApplicationTerminated(dyingApp, pid: pid)
        let result = try await waiter.value
        XCTAssertNil(result)
        XCTAssertFalse(axManager.macOSHiddenAppPIDs.contains(pid))
        XCTAssertFalse(AppAXContextRegistry.isMacOSAppHidden(pid: pid))
    }
}
