// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

private final class StubRunningApplication: NSRunningApplication, @unchecked Sendable {
    private let stubBundleId: String?
    private let stubActivationPolicy: NSApplication.ActivationPolicy
    private let stubTerminated: Bool

    init(
        bundleId: String?,
        activationPolicy: NSApplication.ActivationPolicy = .regular,
        isTerminated: Bool = false
    ) {
        stubBundleId = bundleId
        stubActivationPolicy = activationPolicy
        stubTerminated = isTerminated
        super.init()
    }

    override var bundleIdentifier: String? {
        stubBundleId
    }

    override var activationPolicy: NSApplication.ActivationPolicy {
        stubActivationPolicy
    }

    override var isTerminated: Bool {
        stubTerminated
    }
}

@MainActor
final class AXManagerTests: XCTestCase {
    func testShouldTrackSkipsScreenCaptureAndSystemOverlayBundleIds() {
        let foreignPid: pid_t = ProcessInfo.processInfo.processIdentifier + 1
        let regularApp = StubRunningApplication(bundleId: "com.example.AllowedApp")
        XCTAssertTrue(AXManager.shouldTrack(regularApp, pid: foreignPid))

        let skippedBundleIds = [
            "com.apple.screencaptureui",
            "com.apple.WindowManager",
            "com.apple.ReplayKit.RPVideoOverlay"
        ]
        for bundleId in skippedBundleIds {
            let stub = StubRunningApplication(bundleId: bundleId)
            XCTAssertFalse(
                AXManager.shouldTrack(stub, pid: foreignPid),
                "Expected AXManager.shouldTrack to skip \(bundleId)"
            )
        }
    }
}
