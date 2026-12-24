// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import Synchronization
import XCTest

final class SkyLightWindowQueryBoxingTests: XCTestCase {
    private struct StubEntry: Sendable {
        let id: UInt32
        let pid: Int32
        let level: Int32
        let frame: CGRect
        let cornerRadius: Double
    }

    private struct QueryStubState: Sendable {
        var capturedQueryWindowIDs: [Int64] = []
        var capturedSpacesWindowIDs: [Int64] = []
        var entries: [StubEntry] = []
        var iteratorIndex = -1
        var spacesResult: [UInt64] = []
        var windowQueryCallCount = 0
        var copySpacesCallCount = 0
    }

    private static let stubState = Mutex<QueryStubState>(QueryStubState())

    private static func resetStub(_ configure: (inout QueryStubState) -> Void = { _ in }) {
        var state = QueryStubState()
        configure(&state)
        let configured = state
        stubState.withLock { $0 = configured }
    }

    private static func recordedState() -> QueryStubState {
        stubState.withLock { $0 }
    }

    private static func currentEntry() -> StubEntry {
        let state = recordedState()
        return state.entries[state.iteratorIndex]
    }

    private static func signed64Values(_ array: CFArray) -> [Int64] {
        var result: [Int64] = []
        let count = CFArrayGetCount(array)
        result.reserveCapacity(count)
        for index in 0 ..< count {
            guard let pointer = CFArrayGetValueAtIndex(array, index) else { continue }
            let value = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
            if let number = value as? NSNumber {
                result.append(number.int64Value)
            }
        }
        return result
    }

    private static func recordWindowQuery(_ windowNumbers: CFArray) {
        let ids = signed64Values(windowNumbers)
        stubState.withLock { state in
            state.windowQueryCallCount += 1
            state.capturedQueryWindowIDs = ids
            state.iteratorIndex = -1
        }
    }

    private static func recordSpacesQuery(_ windowNumbers: CFArray) {
        let ids = signed64Values(windowNumbers)
        stubState.withLock { state in
            state.copySpacesCallCount += 1
            state.capturedSpacesWindowIDs = ids
        }
    }

    private static func advanceIterator() -> Bool {
        stubState.withLock { state in
            state.iteratorIndex += 1
            return state.iteratorIndex < state.entries.count
        }
    }

    private static func stubbed(_ base: SkyLightConnectionFunctions) -> SkyLightConnectionFunctions {
        var connections = base
        connections.mainConnectionID = { 77 }
        connections.newConnection = { _, outCid in
            outCid.pointee = 88
            return .success
        }
        connections.releaseConnection = { _ in .success }
        return connections
    }

    private static func stubbed(_ base: SkyLightQueryFunctions) -> SkyLightQueryFunctions {
        var queries = base
        queries.windowQueryWindows = { _, windowNumbers, _ in
            SkyLightWindowQueryBoxingTests.recordWindowQuery(windowNumbers)
            return Unmanaged.passRetained(NSNumber(value: 1) as CFTypeRef)
        }
        queries.windowQueryResultCopyWindows = { _ in
            Unmanaged.passRetained(NSNumber(value: 2) as CFTypeRef)
        }
        queries.windowIteratorGetCount = { _ in
            Int32(SkyLightWindowQueryBoxingTests.recordedState().entries.count)
        }
        queries.windowIteratorAdvance = { _ in SkyLightWindowQueryBoxingTests.advanceIterator() }
        queries.windowIteratorGetWindowID = { _ in SkyLightWindowQueryBoxingTests.currentEntry().id }
        queries.windowIteratorGetPID = { _ in SkyLightWindowQueryBoxingTests.currentEntry().pid }
        queries.windowIteratorGetLevel = { _ in SkyLightWindowQueryBoxingTests.currentEntry().level }
        queries.windowIteratorGetBounds = { _ in SkyLightWindowQueryBoxingTests.currentEntry().frame }
        queries.windowIteratorGetTags = { _ in 0x1 }
        queries.windowIteratorGetAttributes = { _ in 0x2 }
        queries.windowIteratorGetParentID = { _ in 0 }
        queries.windowIteratorGetResolvedCornerRadii = { _, _ in
            let radius = SkyLightWindowQueryBoxingTests.currentEntry().cornerRadius
            return Unmanaged.passRetained([NSNumber(value: radius)] as CFArray)
        }
        queries.windowIteratorGetCornerRadii = { _, _ in nil }
        return queries
    }

    private static func stubbed(_ base: SkyLightSpaceFunctions) -> SkyLightSpaceFunctions {
        var spaces = base
        spaces.copySpacesForWindows = { _, _, windowNumbers in
            SkyLightWindowQueryBoxingTests.recordSpacesQuery(windowNumbers)
            let spaceIDs = SkyLightWindowQueryBoxingTests.recordedState().spacesResult
            return Unmanaged.passRetained(spaceIDs.map { NSNumber(value: $0) } as CFArray)
        }
        return spaces
    }

    @MainActor
    private static func makeStubSkyLight() -> SkyLight {
        let base = SkyLight.shared
        return SkyLight(
            connections: stubbed(base.connections),
            queries: stubbed(base.queries),
            transactions: base.transactions,
            notifications: base.notifications,
            surfaces: base.surfaces,
            spaces: stubbed(base.spaces)
        )
    }

    @MainActor
    func testQueryWindowInfoHandlesHighUInt32AndFiltersMismatchedIteratorEntries() {
        let highWid: UInt32 = 0x8000_0042
        let wrongWid: UInt32 = 999
        let targetFrame = CGRect(x: 10, y: 20, width: 300, height: 200)
        Self.resetStub { state in
            state.entries = [
                StubEntry(id: wrongWid, pid: 10, level: 0, frame: .zero, cornerRadius: 4),
                StubEntry(id: highWid, pid: 55, level: 3, frame: targetFrame, cornerRadius: 12)
            ]
        }
        let skyLight = Self.makeStubSkyLight()

        let info = skyLight.queryWindowInfo(highWid)
        XCTAssertEqual(info?.id, highWid)
        XCTAssertEqual(info?.pid, 55)
        XCTAssertEqual(info?.frame, targetFrame)
        XCTAssertEqual(Self.recordedState().capturedQueryWindowIDs, [Int64(highWid)])

        Self.resetStub { state in
            state.entries = [StubEntry(id: wrongWid, pid: 10, level: 0, frame: targetFrame, cornerRadius: 4)]
        }
        XCTAssertNil(skyLight.queryWindowInfo(highWid))
        XCTAssertNil(skyLight.queryWindowInfo(0))
    }

    @MainActor
    func testCornerSampleHandlesHighUInt32RejectsInvalidIDsAndValidatesIteratorWindowID() {
        let highWid: UInt32 = 0x8000_0100
        let wrongWid: UInt32 = 777
        let targetFrame = CGRect(x: 0, y: 0, width: 400, height: 300)
        Self.resetStub { state in
            state.entries = [
                StubEntry(id: wrongWid, pid: 10, level: 0, frame: targetFrame, cornerRadius: 5),
                StubEntry(id: highWid, pid: 20, level: 0, frame: targetFrame, cornerRadius: 14)
            ]
        }
        let skyLight = Self.makeStubSkyLight()

        let sample = skyLight.cornerSample(forWindowId: Int(highWid))
        XCTAssertEqual(sample?.radii, WindowCornerRadii(uniform: 14))
        XCTAssertEqual(Self.recordedState().capturedQueryWindowIDs, [Int64(highWid)])

        Self.resetStub { state in
            state.entries = [StubEntry(id: wrongWid, pid: 10, level: 0, frame: targetFrame, cornerRadius: 5)]
        }
        XCTAssertNil(skyLight.cornerSample(forWindowId: Int(highWid)))

        Self.resetStub()
        XCTAssertNil(skyLight.cornerSample(forWindowId: 0))
        XCTAssertNil(skyLight.cornerSample(forWindowId: -1))
        XCTAssertNil(skyLight.cornerSample(forWindowId: Int(UInt32.max) + 1))
        XCTAssertEqual(Self.recordedState().windowQueryCallCount, 0)
    }

    @MainActor
    func testSpacesForWindowBoxesHighUInt32AsPositiveNumberAndRejectsZero() {
        let highWid: UInt32 = 0x8000_0001
        Self.resetStub { state in
            state.spacesResult = [11, 22]
        }
        let skyLight = Self.makeStubSkyLight()

        let spaces = skyLight.spacesForWindow(highWid)
        XCTAssertEqual(spaces, [11, 22])
        XCTAssertEqual(Self.recordedState().capturedSpacesWindowIDs, [Int64(highWid)])

        Self.resetStub { state in
            state.spacesResult = [99]
        }
        XCTAssertEqual(skyLight.spacesForWindow(0), [])
        XCTAssertEqual(Self.recordedState().copySpacesCallCount, 0)
    }

    @MainActor
    func testQueryWindowBoundsAndDeferredCornerSampleFilterMismatchedIteratorEntries() async throws {
        let highWid: UInt32 = 0x8000_0200
        let wrongWid: UInt32 = 444
        let targetFrame = CGRect(x: 5, y: 15, width: 320, height: 240)
        Self.resetStub { state in
            state.entries = [
                StubEntry(
                    id: wrongWid,
                    pid: 10,
                    level: 0,
                    frame: CGRect(x: 1, y: 1, width: 50, height: 50),
                    cornerRadius: 4
                ),
                StubEntry(id: highWid, pid: 77, level: 0, frame: targetFrame, cornerRadius: 16)
            ]
        }
        let skyLight = Self.makeStubSkyLight()

        XCTAssertEqual(skyLight.queryWindowBounds([]), [:])
        XCTAssertEqual(skyLight.queryWindowBounds([0]), [:])
        XCTAssertEqual(Self.recordedState().windowQueryCallCount, 0)

        let bounds = skyLight.queryWindowBounds([0, highWid])
        XCTAssertEqual(bounds, [highWid: targetFrame])
        XCTAssertEqual(Self.recordedState().capturedQueryWindowIDs, [Int64(highWid)])

        let deferredSample = try await skyLight.cornerSampleDeferred(
            for: WindowToken(pid: 77, windowId: Int(highWid))
        )
        XCTAssertEqual(deferredSample?.radii, WindowCornerRadii(uniform: 16))
    }
}
