// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

@MainActor
final class IntentLedgerLifecycleTests: XCTestCase {
    func testRetiringBeyondCapacityTrimsRetiredEntriesImmediately() {
        let ledger = IntentLedger()
        var issuedIds: [IntentID] = []

        for index in 0 ..< (IntentLedger.capacity + 8) {
            let intent = ledger.registerActivateApp(pid: pid_t(1000 + index))
            issuedIds.append(intent.id)
        }
        XCTAssertEqual(ledger.entries.count, IntentLedger.capacity + 8)

        for intentId in issuedIds.prefix(12) {
            _ = ledger.cancel(id: intentId)
        }
        XCTAssertEqual(ledger.entries.count, IntentLedger.capacity)
        XCTAssertEqual(ledger.entries.filter { $0.phase == .pending }.count, IntentLedger.capacity - 4)
    }

    func testRegisteringSingletonIntentKindsRetiresPriorPendingAndCancelsDeadlines() {
        let wheel = DeadlineWheel()
        wheel.sleepUntil = { _ in throw CancellationError() }
        defer { wheel.stop() }

        let ledger = IntentLedger()
        ledger.deadlineWheel = wheel

        let firstProbe = ledger.registerSameAppCloseProbe(
            SameAppCloseProbePayload(
                focusedToken: WindowToken(pid: 10, windowId: 1),
                observedToken: WindowToken(pid: 10, windowId: 2),
                source: .focusedWindowChanged,
                observationGeneration: 1
            )
        )
        let firstProbeGeneration = wheel.schedule(intentId: firstProbe.id, after: .seconds(5))

        let secondProbe = ledger.registerSameAppCloseProbe(
            SameAppCloseProbePayload(
                focusedToken: WindowToken(pid: 10, windowId: 3),
                observedToken: WindowToken(pid: 10, windowId: 4),
                source: .focusedWindowChanged,
                observationGeneration: 2
            )
        )
        XCTAssertEqual(ledger.intent(id: firstProbe.id)?.phase, .cancelled)
        XCTAssertFalse(wheel.consumeExpiration(intentId: firstProbe.id, generation: firstProbeGeneration))
        XCTAssertEqual(ledger.openSameAppCloseProbe()?.intent.id, secondProbe.id)

        let firstLease = ledger.registerFocusPolicyLease(owner: .nativeMenu)
        let firstLeaseGeneration = wheel.schedule(intentId: firstLease.id, after: .seconds(5))
        let secondLease = ledger.registerFocusPolicyLease(owner: .nativeMenu)

        XCTAssertEqual(ledger.intent(id: firstLease.id)?.phase, .superseded)
        XCTAssertFalse(wheel.consumeExpiration(intentId: firstLease.id, generation: firstLeaseGeneration))
        XCTAssertEqual(ledger.openIntent(id: secondLease.id)?.id, secondLease.id)
    }

    func testResetCancelsScheduledDeadlinesForPendingIntents() {
        let wheel = DeadlineWheel()
        wheel.sleepUntil = { _ in throw CancellationError() }
        defer { wheel.stop() }

        let ledger = IntentLedger()
        ledger.deadlineWheel = wheel

        let request = ledger.beginManagedRequest(
            token: WindowToken(pid: 55, windowId: 56),
            workspaceId: WorkspaceDescriptor.ID()
        )
        let generation = wheel.schedule(intentId: request.requestId, after: .seconds(5))

        ledger.reset()

        XCTAssertTrue(ledger.entries.isEmpty)
        XCTAssertFalse(wheel.consumeExpiration(intentId: request.requestId, generation: generation))
    }

    func testReusingAwaitingConfirmationManagedRequestResetsRetryCountAndRearmsDeadline() throws {
        let wheel = DeadlineWheel()
        wheel.sleepUntil = { _ in throw CancellationError() }
        defer { wheel.stop() }

        let ledger = IntentLedger()
        ledger.deadlineWheel = wheel
        let token = WindowToken(pid: 66, windowId: 67)
        let workspaceId = WorkspaceDescriptor.ID()

        let initial = ledger.beginManagedRequest(token: token, workspaceId: workspaceId)
        let retried = try XCTUnwrap(
            ledger.recordRetry(
                requestId: initial.requestId,
                source: .focusedWindowChanged,
                retryLimit: 5
            )
        )
        XCTAssertEqual(retried.retryCount, 1)
        let staleGeneration = wheel.schedule(intentId: initial.requestId, after: .seconds(5))

        let reused = ledger.beginManagedRequest(token: token, workspaceId: workspaceId)

        XCTAssertEqual(reused.requestId, initial.requestId)
        XCTAssertEqual(reused.retryCount, 0)
        XCTAssertFalse(wheel.consumeExpiration(intentId: initial.requestId, generation: staleGeneration))
    }
}
