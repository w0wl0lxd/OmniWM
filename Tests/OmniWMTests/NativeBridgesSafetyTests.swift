// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMAudioTap
import OmniWMLayerCorners
import OmniWMMaterialColor
import OmniWMScriptHost
import XCTest

final class NativeBridgesSafetyTests: XCTestCase {
    func testAudioRingRejectsOverflowStartAndPreservesValidReads() throws {
        let ring = try XCTUnwrap(omni_audio_ring_create(2, 8))
        defer { omni_audio_ring_destroy(ring) }

        let samples: [Float] = [1, 3, 2, 4, 5, 7, 6, 8]
        samples.withUnsafeBufferPointer { buffer in
            omni_audio_ring_write(ring, buffer.baseAddress!, 4)
        }
        XCTAssertEqual(omni_audio_ring_position(ring), 4)

        var out = [Float](repeating: 0, count: 4)
        let overflowRead = out.withUnsafeMutableBufferPointer { buffer in
            omni_audio_ring_read(ring, UInt64.max - 1, buffer.baseAddress!, 4)
        }
        XCTAssertFalse(overflowRead)

        let zeroCountOverflow = out.withUnsafeMutableBufferPointer { buffer in
            omni_audio_ring_read(ring, UInt64.max, buffer.baseAddress!, 0)
        }
        XCTAssertFalse(zeroCountOverflow)

        let validRead = out.withUnsafeMutableBufferPointer { buffer in
            omni_audio_ring_read(ring, 0, buffer.baseAddress!, 4)
        }
        XCTAssertTrue(validRead)
        XCTAssertEqual(out, [2, 3, 6, 7])
    }

    func testMaterialSeedHandlesNullPointerWithNonZeroCount() {
        let fallback: UInt32 = 0xFF112233
        XCTAssertEqual(omni_material_seed(nil, 8, fallback), fallback)
        XCTAssertEqual(omni_material_seed(nil, 0, fallback), fallback)
    }

    @MainActor
    func testWindowCoordinatorCaptureBalancesNestedBeginEnd() {
        omniwm_window_manager_begin_coordinator_capture()
        omniwm_window_manager_begin_coordinator_capture()
        omniwm_window_manager_end_coordinator_capture()
        omniwm_window_manager_end_coordinator_capture()
        omniwm_window_manager_end_coordinator_capture()
    }

    @MainActor
    func testWindowManagerOrderRejectsWindowOutMode() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 80, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        XCTAssertFalse(omniwm_window_manager_order(window, .out, 0))
    }
}
