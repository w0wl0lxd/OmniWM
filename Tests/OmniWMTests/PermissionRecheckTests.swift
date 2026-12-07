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

    func testActivationAfterAGrantClearsTheFailureCaptionAndTheIssue() throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let command = try XCTUnwrap(HotkeyBindingRegistry.defaults().first).command
        controller.hotkeys.windowSwitcherEnabled = true
        controller.hotkeys.registrationFailures[command] = .requiresInputMonitoring

        controller.recheckInputPermissions(inputMonitoringGranted: { false })

        XCTAssertEqual(controller.hotkeyRegistrationFailures[command], .requiresInputMonitoring)
        XCTAssertFalse(controller.windowSwitcherInputAvailable)
        XCTAssertTrue(controller.diagnosticsIssues.contains {
            $0.kind == .hotkeyRegistration(command: command.displayName, reason: .requiresInputMonitoring)
        })

        // After the grant the tap exists and the registration plan has no failure.
        let tap = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil)
        controller.hotkeys.hyperTriggerTap = tap
        defer { controller.hotkeys.hyperTriggerTap = nil }
        controller.hotkeys.registrationFailures.removeAll()

        controller.recheckInputPermissions(inputMonitoringGranted: { true })

        XCTAssertTrue(controller.windowSwitcherInputAvailable)
        XCTAssertTrue(controller.hotkeyRegistrationFailures.isEmpty)
        XCTAssertFalse(controller.diagnosticsIssues.contains {
            if case .hotkeyRegistration = $0.kind { true } else { false }
        })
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
