// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import Synchronization
import XCTest

final class SkyLightTransactionScopeTests: XCTestCase {
    private struct TransactionStubState: Sendable {
        var createdCount = 0
        var remainingCreateFailures = 0
        var regionResult: CGError = .success
        var producesRegion = true
        var events: [String] = []

        mutating func createTransaction() -> Int? {
            guard remainingCreateFailures == 0 else {
                remainingCreateFailures -= 1
                return nil
            }
            createdCount += 1
            events.append("create:\(createdCount)")
            return createdCount
        }
    }

    private static let stubState = Mutex<TransactionStubState>(TransactionStubState())

    private static func resetStub(_ configure: (inout TransactionStubState) -> Void = { _ in }) {
        var state = TransactionStubState()
        configure(&state)
        let configured = state
        stubState.withLock { $0 = configured }
    }

    private static func recordedState() -> TransactionStubState {
        stubState.withLock { $0 }
    }

    private static func record(_ event: String) {
        stubState.withLock { $0.events.append(event) }
    }

    private static func transactionID(_ transaction: CFTypeRef) -> Int {
        (transaction as? NSNumber)?.intValue ?? -1
    }

    private static func stubbed(_ base: SkyLightConnectionFunctions) -> SkyLightConnectionFunctions {
        var connections = base
        connections.mainConnectionID = { 42 }
        return connections
    }

    private static func stubbed(_ base: SkyLightTransactionFunctions) -> SkyLightTransactionFunctions {
        var transactions = base
        transactions.transactionCreate = { _ in
            guard let id = SkyLightTransactionScopeTests.stubState.withLock({ $0.createTransaction() })
            else { return nil }
            return Unmanaged.passRetained(NSNumber(value: id) as CFTypeRef)
        }
        transactions.transactionCommit = { transaction, _ in
            let id = SkyLightTransactionScopeTests.transactionID(transaction)
            SkyLightTransactionScopeTests.record("commit:\(id)")
        }
        transactions.transactionOrderWindow = { transaction, wid, order, targetWid in
            let id = SkyLightTransactionScopeTests.transactionID(transaction)
            SkyLightTransactionScopeTests.record("order:\(id):\(wid):\(order):\(targetWid)")
        }
        transactions.transactionMoveWindowWithGroup = { transaction, wid, origin in
            let id = SkyLightTransactionScopeTests.transactionID(transaction)
            SkyLightTransactionScopeTests.record("move:\(id):\(wid):\(Int(origin.x)),\(Int(origin.y))")
        }
        transactions.moveWindow = { _, wid, point in
            let origin = point.pointee
            SkyLightTransactionScopeTests.record("directMove:\(wid):\(Int(origin.x)),\(Int(origin.y))")
            return .success
        }
        return transactions
    }

    private static func stubbed(
        _ base: SkyLightSurfaceFunctions,
        shapeSupported: Bool
    ) -> SkyLightSurfaceFunctions {
        var surfaces = base
        surfaces.newRegionWithRect = { _, outRegion in
            let state = SkyLightTransactionScopeTests.recordedState()
            outRegion.pointee = state.producesRegion ? NSNumber(value: 99) : nil
            return state.regionResult
        }
        surfaces.transactionSetWindowShape = nil
        guard shapeSupported else { return surfaces }
        surfaces.transactionSetWindowShape = { transaction, wid, _, _, _ in
            let id = SkyLightTransactionScopeTests.transactionID(transaction)
            SkyLightTransactionScopeTests.record("shape:\(id):\(wid)")
        }
        return surfaces
    }

    @MainActor
    private static func makeStubSkyLight(shapeSupported: Bool = true) -> SkyLight {
        let base = SkyLight.shared
        return SkyLight(
            connections: stubbed(base.connections),
            queries: base.queries,
            transactions: stubbed(base.transactions),
            notifications: base.notifications,
            surfaces: stubbed(base.surfaces, shapeSupported: shapeSupported),
            spaces: base.spaces
        )
    }

    @MainActor
    func testMoveJoinsAnOpenTransactionAndOpensNone() {
        Self.resetStub()
        let skyLight = Self.makeStubSkyLight()
        let windowId: UInt32 = 101
        skyLight.withTransactionScope {
            XCTAssertTrue(skyLight.moveJoiningOpenTransaction(windowId, origin: .zero))
            XCTAssertNil(skyLight.scopedTransaction)

            var open: CFTypeRef?
            skyLight.withTransaction { open = $0 }
            XCTAssertTrue(skyLight.moveJoiningOpenTransaction(windowId, origin: CGPoint(x: 10, y: 20)))
            XCTAssertTrue(skyLight.scopedTransaction === open)
        }
        XCTAssertEqual(
            Self.recordedState().events,
            ["directMove:101:0,0", "create:1", "move:1:101:10,20", "commit:1"]
        )
    }

    @MainActor
    func testScopeCreatesTransactionOnlyOnFirstUse() throws {
        let skyLight = SkyLight.shared
        var created = false
        skyLight.withTransactionScope {
            XCTAssertNil(skyLight.scopedTransaction)
            var first: CFTypeRef?
            skyLight.withTransaction { first = $0 }
            created = first != nil
            XCTAssertTrue(skyLight.scopedTransaction === first)
            skyLight.withTransaction { second in
                XCTAssertTrue(second === first)
            }
            skyLight.withTransactionScope {
                skyLight.withTransaction { nested in
                    XCTAssertTrue(nested === first)
                }
            }
            XCTAssertTrue(skyLight.scopedTransaction === first)
        }
        XCTAssertNil(skyLight.scopedTransaction)
        guard created else { throw MissingTestPrerequisite("WindowServer transactions unavailable") }
    }

    @MainActor
    func testOrderWindowJoinsActiveScopedTransactionWithoutEarlyCommit() {
        Self.resetStub()
        let skyLight = Self.makeStubSkyLight()

        let committed = skyLight.withTransactionScope {
            XCTAssertTrue(skyLight.transactionReshape(
                201,
                origin: CGPoint(x: 12, y: 34),
                size: CGSize(width: 40, height: 50)
            ))
            skyLight.orderWindow(201, relativeTo: 100, order: .below)
            XCTAssertNotNil(skyLight.scopedTransaction)
        }

        XCTAssertTrue(committed)
        XCTAssertNil(skyLight.scopedTransaction)
        let state = Self.recordedState()
        XCTAssertEqual(state.createdCount, 1)
        XCTAssertEqual(state.events, [
            "create:1",
            "shape:1:201",
            "move:1:201:12,34",
            "order:1:201:-1:100",
            "commit:1"
        ])
    }

    @MainActor
    func testUnscopedOrderWindowCommitsImmediately() {
        Self.resetStub()
        let skyLight = Self.makeStubSkyLight()

        skyLight.orderWindow(301, relativeTo: 300, order: .above)

        let state = Self.recordedState()
        XCTAssertEqual(state.createdCount, 1)
        XCTAssertEqual(state.events, [
            "create:1",
            "order:1:301:1:300",
            "commit:1"
        ])
    }

    @MainActor
    func testUnscopedTransactionAndReshapePropagateCreateAndRegionErrors() {
        let origin = CGPoint(x: 1, y: 2)
        let size = CGSize(width: 10, height: 10)
        Self.resetStub { state in
            state.remainingCreateFailures = .max
        }
        let skyLight = Self.makeStubSkyLight()
        XCTAssertFalse(skyLight.transactionMove(401, origin: origin))
        XCTAssertEqual(skyLight.batchMoveWindows([(windowId: 401, origin: origin)]), .unavailable)

        Self.resetStub { state in
            state.regionResult = .failure
        }
        XCTAssertFalse(skyLight.transactionReshape(401, origin: origin, size: size))
        XCTAssertEqual(Self.recordedState().createdCount, 0)

        Self.resetStub { state in
            state.producesRegion = false
        }
        XCTAssertFalse(skyLight.transactionReshape(401, origin: origin, size: size))
        XCTAssertEqual(Self.recordedState().createdCount, 0)

        Self.resetStub()
        let shapelessSkyLight = Self.makeStubSkyLight(shapeSupported: false)
        XCTAssertFalse(shapelessSkyLight.transactionReshape(401, origin: origin, size: size))
        XCTAssertEqual(Self.recordedState().createdCount, 0)
    }

    @MainActor
    func testScopedTransactionPropagatesCreateFailure() {
        Self.resetStub { state in
            state.remainingCreateFailures = .max
        }
        let skyLight = Self.makeStubSkyLight()

        var batchResult: SkyLight.TransactionSubmissionResult?
        var moveResult: Bool?
        let committed = skyLight.withTransactionScope {
            moveResult = skyLight.transactionMove(501, origin: CGPoint(x: 5, y: 6))
            batchResult = skyLight.batchMoveWindows([(windowId: 502, origin: CGPoint(x: 7, y: 8))])
            skyLight.orderWindow(503, relativeTo: 500, order: .above)
        }

        XCTAssertEqual(moveResult, false)
        XCTAssertEqual(batchResult, .unavailable)
        XCTAssertFalse(committed)
        XCTAssertFalse(skyLight.lastScopedCommitSucceeded)
        XCTAssertEqual(Self.recordedState().events, [])
    }

    @MainActor
    func testScopedCreateFailureNeverFallsBackToAnUnscopedCommit() {
        Self.resetStub { state in
            state.remainingCreateFailures = 1
        }
        let skyLight = Self.makeStubSkyLight()

        var moveResult: Bool?
        var eventsAfterFailure: [String]?
        var batchResult: SkyLight.TransactionSubmissionResult?
        let committed = skyLight.withTransactionScope {
            moveResult = skyLight.transactionMove(511, origin: CGPoint(x: 1, y: 2))
            eventsAfterFailure = Self.recordedState().events
            batchResult = skyLight.batchMoveWindows([(windowId: 512, origin: CGPoint(x: 3, y: 4))])
        }

        XCTAssertEqual(moveResult, false)
        XCTAssertEqual(eventsAfterFailure, [])
        XCTAssertEqual(batchResult, .deferred)
        XCTAssertFalse(committed)
        XCTAssertEqual(Self.recordedState().events, ["create:1", "move:1:512:3,4", "commit:1"])

        let recovered = skyLight.withTransactionScope {
            skyLight.transactionHide(513)
        }
        XCTAssertTrue(recovered)
        XCTAssertTrue(skyLight.lastScopedCommitSucceeded)
    }

    @MainActor
    func testFlushScopedTransactionCommitsPriorOrderBeforeSubsequentOperations() {
        Self.resetStub()
        let skyLight = Self.makeStubSkyLight()

        let committed = skyLight.withTransactionScope {
            skyLight.orderWindow(601, relativeTo: 600, order: .below)
            skyLight.flushScopedTransaction()
            XCTAssertNil(skyLight.scopedTransaction)
            XCTAssertTrue(skyLight.transactionMove(602, origin: CGPoint(x: 10, y: 20)))
        }

        XCTAssertTrue(committed)
        let state = Self.recordedState()
        XCTAssertEqual(state.createdCount, 2)
        XCTAssertEqual(state.events, [
            "create:1",
            "order:1:601:-1:600",
            "commit:1",
            "create:2",
            "move:2:602:10,20",
            "commit:2"
        ])
    }
}
