// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import Synchronization
import XCTest

final class InputTapThreadProviderTests: XCTestCase {
    func testReadingTouchCountProviderDoesNotDeepenItsCallStack() {
        let thread = InputTapThread()
        let base = Mutex<UInt>(0)
        let depth = Mutex<UInt>(0)
        thread.touchCountProvider = {
            let here = stackAddress()
            depth.withLock { $0 = base.withLock { $0 } &- here }
            return 0
        }
        func callDepth() -> UInt {
            base.withLock { $0 = stackAddress() }
            _ = thread.touchCountProvider?()
            return depth.withLock { $0 }
        }
        let first = callDepth()
        for _ in 0 ..< 1000 {
            _ = thread.touchCountProvider
        }
        XCTAssertEqual(callDepth(), first)
    }

    @MainActor
    func testTouchCountProviderFallbackSurvivesInPlaceSleepWakeRevalidation() async throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let handler = controller.mouseEventHandler
        handler.setup()
        defer { handler.cleanup() }

        let backend = FakeMultitouchBackend()
        let device = FakeMultitouchBackend.device(pointer: 0xC1, registryId: 303)
        backend.enumerations = [
            FakeMultitouchBackend.enumeration([device]),
            FakeMultitouchBackend.enumeration([device])
        ]
        let sleeper = ManualMultitouchSleeper()
        let source = MultitouchGestureSource(
            operations: backend.operations(sleeper: sleeper),
            topologyMonitoringEnabled: false
        )
        addTeardownBlock { @MainActor in
            source.shutdown()
            await sleeper.resumeAll()
        }

        XCTAssertTrue(handler.installMultitouchSource(source))
        try await sleeper.waitForScheduledSleep(of: source)
        try await sleeper.resumeNext()
        try await sleeper.waitForScheduledSleep(of: source)

        source.suspendForSleep()
        XCTAssertNil(handler.inputTapThread.touchCountProvider)
        source.requestRevalidation(.wake)
        try await sleeper.waitForScheduledSleep(of: source)
        try await sleeper.resumeNext()
        try await sleeper.waitForScheduledSleep(of: source)

        let generation = try XCTUnwrap(source.diagnosticsSnapshot().activeGeneration)
        _ = source.rawFrameMailbox.offer(
            MultitouchGestureSource.RawFrame(
                touches: [.init(x: 0.4, y: 0.5), .init(x: 0.5, y: 0.5), .init(x: 0.6, y: 0.5)],
                timestamp: 1.0
            ),
            generation: generation,
            slot: 0
        )

        handler.beginPerformanceCapture()
        defer { _ = handler.endPerformanceCapture() }

        let scrollEvent = try makeScrollEvent()
        scrollEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(CGScrollPhase.began.rawValue))

        XCTAssertFalse(handler.inputTapThread.filterSnapshot.gestureActiveOrLatched)
        _ = MouseEventHandler.processTapCallback(type: .scrollWheel, event: scrollEvent)
        XCTAssertEqual(handler.performanceSnapshot()?.cgEvents, 1)
    }

    @MainActor
    func testContinuousPhaseLessScrollRoutesToAuthoritativeTapWhenGestureCandidate() throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let handler = controller.mouseEventHandler
        handler.setup()
        handler.beginPerformanceCapture()
        defer {
            _ = handler.endPerformanceCapture()
            handler.cleanup()
        }

        let scrollEvent = try makeScrollEvent()
        scrollEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        scrollEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
        scrollEvent.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)

        handler.inputTapThread.touchCountProvider = { 0 }
        XCTAssertFalse(MouseEventHandler.processTapCallback(type: .scrollWheel, event: scrollEvent))
        XCTAssertEqual(handler.performanceSnapshot()?.cgEvents, 0)

        handler.inputTapThread.touchCountProvider = { 3 }
        _ = MouseEventHandler.processTapCallback(type: .scrollWheel, event: scrollEvent)
        XCTAssertEqual(handler.performanceSnapshot()?.cgEvents, 1)

        handler.inputTapThread.clearTouchCountProvider()
        XCTAssertFalse(MouseEventHandler.processTapCallback(type: .scrollWheel, event: scrollEvent))
        XCTAssertEqual(handler.performanceSnapshot()?.cgEvents, 1)
    }

    private func makeScrollEvent() throws -> CGEvent {
        try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: -10,
            wheel2: 0,
            wheel3: 0
        ))
    }
}

@inline(never) private func stackAddress() -> UInt {
    var marker = 0
    return withUnsafeMutablePointer(to: &marker) { UInt(bitPattern: $0) }
}
