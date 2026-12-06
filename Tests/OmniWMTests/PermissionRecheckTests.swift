// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class PermissionRecheckTests: XCTestCase {
    func testActivationRefreshesFailureSnapshotsWithoutRetryWhenPermissionIsMissing() throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let command = try XCTUnwrap(HotkeyBindingRegistry.defaults().first).command
        controller.hotkeys.registrationFailures[command] = .requiresInputMonitoring
        XCTAssertTrue(controller.hotkeyRegistrationFailures.isEmpty)
        var reads = 0

        controller.recheckInputPermissions(inputMonitoringGranted: {
            reads += 1
            return false
        })

        XCTAssertEqual(controller.hotkeyRegistrationFailures[command], .requiresInputMonitoring)
        XCTAssertFalse(controller.hotkeys.isRunning)
        XCTAssertLessThanOrEqual(reads, 1)
    }

    func testRetryRunsOnlyWhenRunningWantedAndGranted() {
        let hotkeys = HotkeyCenter()
        XCTAssertFalse(hotkeys.retryEventTapAfterPermissionChange(inputMonitoringGranted: { true }))
        hotkeys.start()
        defer { hotkeys.stop() }
        if hotkeys.hyperTriggerTap != nil {
            XCTAssertFalse(hotkeys.retryEventTapAfterPermissionChange(inputMonitoringGranted: { true }))
            return
        }
        hotkeys.windowSwitcherEnabled = true
        XCTAssertFalse(hotkeys.retryEventTapAfterPermissionChange(inputMonitoringGranted: { false }))
        XCTAssertTrue(hotkeys.retryEventTapAfterPermissionChange(inputMonitoringGranted: { true }))
    }

    func testRelaunchTerminatesOncePerRequestAndReportsFailure() {
        let installer = RelaunchRecorder()
        XCTAssertTrue(AppRelauncher.relaunch(makeInstaller: { installer }))
        XCTAssertEqual(installer.relaunchCount, 1)

        let failing = RelaunchRecorder()
        failing.failure = AppSelfUpdateError.relaunchUnavailable(1)
        XCTAssertFalse(AppRelauncher.relaunch(makeInstaller: { failing }))
        XCTAssertEqual(failing.relaunchCount, 1)
    }
}

@MainActor
private final class RelaunchRecorder: AppUpdateInstalling {
    var failure: (any Error)?
    private(set) var relaunchCount = 0
    var canInstall: Bool {
        false
    }

    func isInstalled(_ release: GitHubRelease) -> Bool {
        false
    }

    func install(_ release: GitHubRelease) async throws {
        await Task.yield()
    }

    func relaunch() throws {
        relaunchCount += 1
        if let failure { throw failure }
    }
}
