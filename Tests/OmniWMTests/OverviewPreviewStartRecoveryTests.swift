// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import ScreenCaptureKit
import XCTest

@MainActor
final class OverviewPreviewStartRecoveryTests: XCTestCase {
    @MainActor
    private final class DiscoveryProbe {
        var calls = 0
        var cancellations = 0
        var onDiscover: @MainActor () -> Void = {}
        var onCancel: @MainActor () -> Void = {}
        private var pending: [CheckedContinuation<Void, Never>] = []

        func discover() async -> [SCWindow] {
            calls += 1
            onDiscover()
            await withTaskCancellationHandler {
                await withCheckedContinuation { pending.append($0) }
            } onCancel: {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.cancellations += 1
                    self.onCancel()
                    self.answerAll()
                }
            }
            return []
        }

        func answerAll() {
            let waiting = pending
            pending.removeAll()
            for continuation in waiting { continuation.resume() }
        }
    }

    private let token = WindowToken(pid: 123, windowId: 1)

    private func handle(_ id: Int) -> WindowHandle {
        WindowHandle(id: WindowToken(pid: 123, windowId: id))
    }

    private func makeCoordinator(
        _ probe: DiscoveryProbe,
        _ sleeper: OverviewPreviewManualSleeper
    ) -> PreviewCaptureCoordinator {
        PreviewCaptureCoordinator(
            ownedWindowRegistry: OwnedWindowRegistry(),
            sleep: { try await sleeper.sleep(for: $0) },
            discoverWindows: { await probe.discover() }
        )
    }

    private func beginDiscovery(
        on coordinator: PreviewCaptureCoordinator,
        _ probe: DiscoveryProbe,
        released: XCTestExpectation? = nil
    ) async -> Task<Int?, Never> {
        let discovering = expectation(description: "discovery requested")
        discovering.assertForOverFulfill = false
        probe.onDiscover = { discovering.fulfill() }
        let lookup = lookUp(on: coordinator, released: released)
        await fulfillment(of: [discovering], timeout: failureBound)
        return lookup
    }

    private func joinDiscovery(
        on coordinator: PreviewCaptureCoordinator,
        released: XCTestExpectation? = nil
    ) async -> Task<Int?, Never> {
        let joining = expectation(description: "second caller running")
        let lookup = lookUp(on: coordinator, willCall: { joining.fulfill() }, released: released)
        await fulfillment(of: [joining], timeout: failureBound)
        return lookup
    }

    private func lookUp(
        on coordinator: PreviewCaptureCoordinator,
        willCall: @escaping @MainActor () -> Void = {},
        released: XCTestExpectation?
    ) -> Task<Int?, Never> {
        Task { [token] in
            willCall()
            let count = await coordinator.window(for: token).discoveredCount
            released?.fulfill()
            return count
        }
    }

    func testUnansweredStartsReleaseTheirSlotsAndAreRequestedAgain() async throws {
        let sleeper = OverviewPreviewManualSleeper()
        let driver = OverviewPreviewTestDriver()
        defer {
            driver.finish()
            sleeper.resumeAll()
        }
        let capture = driver.makeCapture(sleep: { try await sleeper.sleep(for: $0) })
        let handles = (1 ... 5).map(handle)
        let requests = handles.map { OverviewPreviewRequest(handle: $0, pixelWidth: 80, pixelHeight: 60) }
        capture.reconcile(represented: Set(handles), visible: requests)

        let slots = handles.count - 1
        try await driver.waitForStarts(slots)
        for _ in 0 ..< slots { sleeper.resumeNext() }
        try await driver.waitForStarts(handles.count)

        sleeper.resumeNext()
        try await driver.waitForStops(handles.count)
        XCTAssertFalse(capture.hasPendingFirstFrames)

        driver.completeAllStarts()
        try await driver.waitForStops(handles.count * 2)
        XCTAssertTrue(driver.streams.allSatisfy { $0.stopCount == 2 })

        capture.reconcile(represented: Set(handles), visible: requests)
        try await driver.waitForStarts(handles.count + 1)
        let replacement = driver.streams[handles.count]
        let frame = try makeOverviewPreviewFrame()
        let published = expectation(description: "replacement preview published")
        capture.onPreview = { handle, delivered in
            if handle === replacement.request.handle, delivered === frame { published.fulfill() }
        }
        replacement.completeStart()
        replacement.output.offer(frame)
        await fulfillment(of: [published], timeout: failureBound)
        XCTAssertTrue(capture.preview(for: replacement.request.handle) === frame)
        try await driver.waitForStarts(handles.count * 2)
    }

    func testHungWindowDiscoveryReleasesItsCallersAndIsRequestedAgain() async throws {
        let sleeper = OverviewPreviewManualSleeper()
        let probe = DiscoveryProbe()
        defer {
            probe.answerAll()
            sleeper.resumeAll()
        }
        let coordinator = makeCoordinator(probe, sleeper)
        let released = expectation(description: "callers released")
        released.expectedFulfillmentCount = 2
        let first = await beginDiscovery(on: coordinator, probe, released: released)
        let second = await joinDiscovery(on: coordinator, released: released)

        sleeper.resumeNext()
        await fulfillment(of: [released], timeout: failureBound)
        probe.answerAll()
        let firstCount = await first.value
        let secondCount = await second.value
        XCTAssertNil(firstCount)
        XCTAssertNil(secondCount)
        XCTAssertEqual(probe.calls, 1)

        let retry = await beginDiscovery(on: coordinator, probe)
        XCTAssertEqual(probe.calls, 2)
        probe.answerAll()
        let retryCount = await retry.value
        XCTAssertEqual(retryCount, 0)
    }

    func testDiscoveryInFlightIsSharedUntilItsDeadline() async throws {
        let sleeper = OverviewPreviewManualSleeper()
        let probe = DiscoveryProbe()
        defer { sleeper.resumeAll() }
        let coordinator = makeCoordinator(probe, sleeper)
        let first = await beginDiscovery(on: coordinator, probe)
        let second = await joinDiscovery(on: coordinator)

        probe.answerAll()
        let firstCount = await first.value
        let secondCount = await second.value
        XCTAssertEqual(firstCount, 0)
        XCTAssertNil(secondCount)
        XCTAssertEqual(probe.calls, 1)
    }

    func testDiscoveryTimeoutCancelsUnderlyingDiscoveryTask() async {
        let sleeper = OverviewPreviewManualSleeper()
        let probe = DiscoveryProbe()
        defer {
            probe.answerAll()
            sleeper.resumeAll()
        }
        let cancelled = expectation(description: "losing discovery task cancelled on timeout")
        probe.onCancel = { cancelled.fulfill() }
        let coordinator = makeCoordinator(probe, sleeper)
        let released = expectation(description: "caller released on timeout")
        let lookup = await beginDiscovery(on: coordinator, probe, released: released)

        sleeper.resumeNext()
        await fulfillment(of: [released, cancelled], timeout: failureBound)
        let count = await lookup.value
        XCTAssertNil(count)
        XCTAssertEqual(probe.cancellations, 1)
    }

    func testCancellingOnlyDiscoveryWaiterReleasesPromptlyAndCancelsDiscovery() async {
        let sleeper = OverviewPreviewManualSleeper()
        let probe = DiscoveryProbe()
        defer {
            probe.answerAll()
            sleeper.resumeAll()
        }
        let cancelled = expectation(description: "abandoned discovery cancelled")
        probe.onCancel = { cancelled.fulfill() }
        let coordinator = makeCoordinator(probe, sleeper)
        let released = expectation(description: "cancelled caller released promptly")
        let lookup = await beginDiscovery(on: coordinator, probe, released: released)

        lookup.cancel()
        await fulfillment(of: [released, cancelled], timeout: failureBound)
        let count = await lookup.value
        XCTAssertNil(count)
        XCTAssertEqual(probe.cancellations, 1)
    }

    func testCancellingOneDiscoveryWaiterKeepsSharedDiscoveryAliveForRemainingCaller() async {
        let sleeper = OverviewPreviewManualSleeper()
        let probe = DiscoveryProbe()
        defer {
            probe.answerAll()
            sleeper.resumeAll()
        }
        let coordinator = makeCoordinator(probe, sleeper)
        let firstReleased = expectation(description: "cancelled waiter released")
        let first = await beginDiscovery(on: coordinator, probe, released: firstReleased)
        let second = await joinDiscovery(on: coordinator)

        first.cancel()
        await fulfillment(of: [firstReleased], timeout: failureBound)
        XCTAssertEqual(probe.cancellations, 0)

        probe.answerAll()
        let firstCount = await first.value
        let secondCount = await second.value
        XCTAssertNil(firstCount)
        XCTAssertNil(secondCount)
        XCTAssertEqual(probe.calls, 1)
        XCTAssertEqual(probe.cancellations, 0)
    }

    func testDiscoveryToleratesDuplicateWindowRecordsFromScreenCaptureKit() {
        let duplicateToken = token
        let otherToken = WindowToken(pid: token.pid, windowId: token.windowId + 1)
        let ineligibleToken = WindowToken(pid: token.pid, windowId: token.windowId + 2)
        let entries: [(token: WindowToken?, label: String)] = [
            (duplicateToken, "first"),
            (duplicateToken, "latest"),
            (otherToken, "other"),
            (ineligibleToken, "ineligible"),
            (nil, "ownerless")
        ]

        let indexed = PreviewCaptureCoordinator.indexDiscoveredWindows(
            entries,
            token: \.token,
            isCaptureEligible: { $0 != ineligibleToken.windowId }
        )

        XCTAssertEqual(indexed.count, 2)
        XCTAssertEqual(indexed[duplicateToken]?.label, "latest")
        XCTAssertEqual(indexed[otherToken]?.label, "other")
        XCTAssertNil(indexed[ineligibleToken])
    }
}
