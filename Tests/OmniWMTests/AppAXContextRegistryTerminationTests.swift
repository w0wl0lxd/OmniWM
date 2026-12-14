// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

private final class TerminatedApplication: NSRunningApplication, @unchecked Sendable {
    override var activationPolicy: NSApplication.ActivationPolicy {
        .regular
    }

    override var isTerminated: Bool {
        true
    }

    override var bundleIdentifier: String? {
        "test.terminated"
    }

    override var localizedName: String? {
        "Terminated"
    }
}

@MainActor
final class AppAXContextRegistryTerminationTests: XCTestCase {
    func testContextCreatedForAnAppThatTerminatedMidCreationIsNotRegistered() async throws {
        let pid: pid_t = 999_710
        defer { AppAXContextRegistry.contexts[pid]?.destroy() }

        let context = try await AppAXContextRegistry.getOrCreate(TerminatedApplication(), pid: pid)

        XCTAssertNil(context)
        XCTAssertNil(AppAXContextRegistry.contexts[pid])
    }
}
