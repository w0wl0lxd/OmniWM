// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import Synchronization
import XCTest

final class SkyLightTransactionScopeTests: XCTestCase {
    private struct TransactionStubState: Sendable {
        var nextTransactionID = 1
        var createdCount = 0
        var regionResult: CGError = .success
        var produceNilRegion = false
        var events: [String] = []
        var failCreate = false
    }

    private static let stubState = Mutex<TransactionStubState>(TransactionStubState())

    private static func resetStub(_ configure: (inout TransactionStubState) -> Void = { _ in }) {
        stubState.withLock { state in
            state = TransactionStubState()
            configure(&state)
        }
    }

    @MainActor
    private static func makeStubSkyLight(shapeSupported: Bool = true) -> SkyLight {
        let base = SkyLight.shared
        var connections = base.connections
        connections.mainConnectionID = { 42 }

        var transactions = base.transactions
        transactions.transactionCreate = { _ in
            stubState.withLock { state in
                guard !state.failCreate else { return nil }
                state.createdCount += 1
                let id = state.nextTransactionID
                state.nextTransactionID += 1
                state.events.append("create:\(id)")
                let token = NSNumber(value: id) as CFTypeRef
                return Unmanaged.passRetained(token)
            }
        }
        transactions.transactionCommit = { transaction, _ in
            let id = (transaction as? NSNumber)?.intValue ?? -1
            stubState.withLock { state in
                state.events.append("commit:\(id)")
            }
        }
        transactions.transactionOrderWindow = { transaction, wid, order, targetWid in
            let id = (transaction as? NSNumber)?.intValue ?? -1
            stubState.withLock { state in
                state.events.append("order:\(id):\(wid):\(order):\(targetWid)")
            }
        }
        transactions.transactionMoveWindowWithGroup = { transaction, wid, origin in
            let id = (transaction as? NSNumber)?.intValue ?? -1
            stubState.withLock { state in
                state.events.append("move:\(id):\(wid):\(Int(origin.x)),\(Int(origin.y))")
            }
        }
        transactions.moveWindow = { _, wid, point in
            stubState.withLock { state in
                state.events.append("directMove:\(wid):\(Int(point.pointee.x)),\(Int(point.pointee.y))")
                return .success
            }
        }

        var surfaces = base.surfaces
        surfaces.newRegionWithRect = { _, outRegion in
            stubState.withLock { state in
                if state.regionResult == .success, !state.produceNilRegion {
                    outRegion.pointee = NSNumber(value: 99) as CFTypeRef
                } else {
                    outRegion.pointee = nil
                }
                return state.regionResult
            }
        }
        surfaces.transactionSetWindowLevel = { transaction, wid, level in
            let id = (transaction as? NSNumber)?.intValue ?? -1
            stubState.withLock { state in
                state.events.append("level:\(id):\(wid):\(level)")
            }
        }
        if shapeSupported {
            surfaces.transactionSetWindowShape = { transaction, wid, _, _, _ in
                let id = (transaction as? NSNumber)?.intValue ?? -1
                stubState.withLock { state in
                    state.events.append("shape:\(id):\(wid)")
                }
            }
        } else {
            surfaces.transactionSetWindowShape = nil
        }

        return SkyLight(
            connections: connections,
            queries: base.queries,
            transactions: transactions,
            notifications: base.notifications,
            surfaces: surfaces,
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
        let events = Self.stubState.withLock(\.events)
        XCTAssertEqual(events, ["directMove:101:0,0", "create:1", "move:1:101:10,20", "commit:1"])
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
        let state = Self.stubState.withLock { $0 }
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

        let state = Self.stubState.withLock { $0 }
        XCTAssertEqual(state.createdCount, 1)
        XCTAssertEqual(state.events, [
            "create:1",
            "order:1:301:1:300",
            "commit:1"
        ])
    }

    @MainActor
    func testUnscopedTransactionAndReshapePropagateCreateAndRegionErrors() {
        Self.resetStub { state in
            state.failCreate = true
        }
        let skyLight = Self.makeStubSkyLight()
        XCTAssertFalse(skyLight.transactionMove(401, origin: CGPoint(x: 1, y: 2)))
        XCTAssertEqual(skyLight.batchMoveWindows([(windowId: 401, origin: CGPoint(x: 1, y: 2))]), .unavailable)

        Self.resetStub { state in
            state.regionResult = .failure
        }
        XCTAssertFalse(
            skyLight.transactionReshape(401, origin: CGPoint(x: 1, y: 2), size: CGSize(width: 10, height: 10))
        )
        XCTAssertEqual(Self.stubState.withLock(\.createdCount), 0)

        Self.resetStub { state in
            state.produceNilRegion = true
        }
        XCTAssertFalse(
            skyLight.transactionReshape(401, origin: CGPoint(x: 1, y: 2), size: CGSize(width: 10, height: 10))
        )
        XCTAssertEqual(Self.stubState.withLock(\.createdCount), 0)

        Self.resetStub()
        let shapelessSkyLight = Self.makeStubSkyLight(shapeSupported: false)
        XCTAssertFalse(
            shapelessSkyLight.transactionReshape(401, origin: CGPoint(x: 1, y: 2), size: CGSize(width: 10, height: 10))
        )
        XCTAssertEqual(Self.stubState.withLock(\.createdCount), 0)
    }

    @MainActor
    func testScopedTransactionPropagatesCreateFailureWithoutUnscopedFallback() {
        Self.resetStub { state in
            state.failCreate = true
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
        XCTAssertEqual(Self.stubState.withLock(\.events), [])
    }

    @MainActor
    func testFlushScopedTransactionCommitsPriorOrderBeforeSubsequentOperations() {
        Self.resetStub()
        let skyLight = Self.makeStubSkyLight()

        let committed = skyLight.withTransactionScope {
            skyLight.orderWindow(601, relativeTo: 600, order: .below)
            skyLight.flushScopedTransaction()
            XCTAssertTrue(skyLight.transactionMove(602, origin: CGPoint(x: 10, y: 20)))
        }

        XCTAssertTrue(committed)
        let state = Self.stubState.withLock { $0 }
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
