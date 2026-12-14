// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
final class ClipboardPollingTests: XCTestCase {
    func testRunLoopTimerAllowsHalfTheIntervalAsSlack() {
        let timer = ClipboardHistoryRunLoopTimer(interval: 3600, action: {})
        defer { timer.invalidate() }

        XCTAssertEqual(timer.tolerance, 1800)
    }

    func testRunLoopTimerRunsTheActionInsideTheFireWithoutSpawningATask() {
        let fires = MutableCounter()
        let timer = ClipboardHistoryRunLoopTimer(interval: 3600, action: { fires.value += 1 })
        defer { timer.invalidate() }

        timer.fire()
        // A Task would run the action after this line, not inside the fire.
        XCTAssertEqual(fires.value, 1)
        timer.fire()
        XCTAssertEqual(fires.value, 2)
    }

    func testPollUsesHalfSecondIntervalAndReadsNothingWhileTheChangeCountIsUnchanged() async throws {
        let captured = expectation(description: "capture after a change")
        captured.assertForOverFulfill = false
        let timer = RecordingClipboardTimer()
        let intervals = Mutex<[TimeInterval]>([])
        let captures = Mutex(0)
        let changeCount = MutableCounter()
        var environment = ClipboardHistoryServiceEnvironment()
        environment.pasteboardChangeCount = { changeCount.value }
        environment.capturePasteboard = { _ in
            captures.withLock { $0 += 1 }
            captured.fulfill()
            return nil
        }
        environment.makeTimer = { interval, action in
            intervals.withLock { $0.append(interval) }
            timer.action = action
            return timer
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipboardPollingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let configuration = ClipboardHistoryConfiguration(
            isEnabled: true,
            maxItems: 10,
            maxItemBytes: 4096,
            maxTotalBytes: 40960,
            storageDirectory: directory
        )
        let service = ClipboardHistoryService(configuration: configuration, environment: environment)

        service.start()
        for _ in 0 ..< 20 {
            timer.action?()
        }

        XCTAssertEqual(intervals.withLock { $0 }, [0.5])
        XCTAssertEqual(captures.withLock { $0 }, 0)

        // Positive control: one change gives exactly one capture, however many fires follow.
        changeCount.value = 1
        for _ in 0 ..< 5 {
            timer.action?()
        }
        await fulfillment(of: [captured], timeout: failureBound)
        XCTAssertEqual(captures.withLock { $0 }, 1)
        service.stop()
    }
}

@MainActor
private final class RecordingClipboardTimer: ClipboardHistoryTimer {
    var action: (@MainActor () -> Void)?

    func invalidate() {
        action = nil
    }
}

@MainActor
private final class MutableCounter {
    var value = 0
}
