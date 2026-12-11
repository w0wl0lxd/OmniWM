// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class DiagnosticsAlwaysOnRecorderTests: XCTestCase {
    func testInteractionMonitorWriteRecorderFormatsAndResets() {
        let recorder = InteractionMonitorWriteRecorder.shared
        recorder.reset()
        XCTAssertEqual(recorder.dump(), "none")

        recorder.record(
            field: .interaction,
            oldValue: nil,
            newValue: Monitor.ID(displayId: 2),
            reason: "focusChanged"
        )
        recorder.record(
            field: .previous,
            oldValue: Monitor.ID(displayId: 2),
            newValue: Monitor.ID(displayId: 3),
            reason: "topologyChanged"
        )

        let dump = recorder.dump()
        XCTAssertTrue(dump.contains("interaction nil->2 reason=focusChanged"))
        XCTAssertTrue(dump.contains("previous 2->3 reason=topologyChanged"))

        recorder.reset()
        XCTAssertEqual(recorder.dump(), "none")
    }

    func testRawAXAlwaysOnRetainsRecentWhileCaptureWindowIsScoped() {
        let recorder = RawAXNotificationTrace.shared

        recorder.record(name: "ax.recent", pid: 1, windowId: nil)
        XCTAssertTrue(recorder.recentDump().contains("ax.recent"))

        recorder.beginCapture()
        recorder.record(name: "ax.during", pid: 7, windowId: 42)
        recorder.endCapture()
        recorder.record(name: "ax.after", pid: 1, windowId: nil)

        let captured = recorder.dump()
        XCTAssertTrue(captured.contains("ax.during"))
        XCTAssertFalse(captured.contains("ax.after"))
        XCTAssertFalse(captured.contains("ax.recent"))
        XCTAssertTrue(recorder.recentDump().contains("ax.after"))
    }

    func testFallbackFiringRecorderCapsDistinctKeysAndAccumulatesOverflow() {
        let recorder = FallbackFiringRecorder(maxDistinctKeys: 3)
        recorder.note(.skylight, "key1", 2)
        recorder.note(.skylight, "key2", 1)
        recorder.note(.ax, "key3", 4)
        recorder.note(.skylight, "key1", 3)
        recorder.note(.input, "overflowA", 5)
        recorder.note(.input, "overflowB", 6)

        let dump = recorder.dump()
        XCTAssertTrue(dump.contains("key1=5"))
        XCTAssertTrue(dump.contains("key2=1"))
        XCTAssertTrue(dump.contains("key3=4"))
        XCTAssertTrue(dump.contains("_overflow=11"))
        XCTAssertFalse(dump.contains("overflowA"))
        XCTAssertFalse(dump.contains("overflowB"))

        recorder.reset()
        XCTAssertEqual(recorder.dump(), "none — no fallback/failure has fired since launch")
    }

    func testInteractionMonitorWriteRecorderBoundsReasonString() {
        let recorder = InteractionMonitorWriteRecorder.shared
        recorder.reset()
        defer { recorder.reset() }

        let oversized = String(repeating: "r", count: RuntimeTraceLimits.diagnosticStringBytes + 1_000)
        recorder.record(field: .interaction, oldValue: nil, newValue: Monitor.ID(displayId: 1), reason: oversized)

        let dump = recorder.dump()
        XCTAssertLessThanOrEqual(dump.utf8.count, RuntimeTraceLimits.diagnosticStringBytes + 128)
    }
}
