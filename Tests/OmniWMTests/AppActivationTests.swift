// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class AppActivationTests: XCTestCase {
    private final class ApplicationSpy: ApplicationActivating {
        var activations = 0

        func activate() {
            activations += 1
        }
    }

    func testActivateCallsTheCooperativeActivationOnce() {
        let spy = ApplicationSpy()

        AppActivation.activate(spy)

        XCTAssertEqual(spy.activations, 1)
    }

    func testEachCallActivatesAgain() {
        let spy = ApplicationSpy()

        AppActivation.activate(spy)
        AppActivation.activate(spy)

        XCTAssertEqual(spy.activations, 2)
    }

    func testTheApplicationObjectConformsToTheSeam() {
        let application: any ApplicationActivating = NSApplication.shared

        XCTAssertTrue(application is NSApplication)
    }
}
