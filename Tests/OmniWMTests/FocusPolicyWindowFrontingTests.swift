// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class FocusPolicyWindowFrontingTests: XCTestCase {
    func testWindowFrontingLeaseControls() {
        let cases: [(label: String, owner: FocusPolicyLeaseOwner?, reason: String?, allowed: Bool)] = [
            ("no lease", nil, nil, true),
            ("unrelated recovery", .windowCloseFocusRecovery, "close_recovery", true),
            ("foreign UI", .foreignTransientUI, "foreign_menu", false)
        ]
        for row in cases {
            let engine = FocusPolicyEngine()
            if let owner = row.owner, let reason = row.reason {
                engine.beginLease(
                    owner: owner, reason: reason, suppressesFocusFollowsMouse: true, duration: nil
                )
            }
            let decision = engine.evaluate(.windowFronting)
            XCTAssertEqual(decision.allowsFocusChange, row.allowed, row.label)
            if row.owner == .foreignTransientUI {
                XCTAssertEqual(decision.reason, "foreign_menu")
                engine.endLease(owner: .foreignTransientUI)
                XCTAssertTrue(engine.evaluate(.windowFronting).allowsFocusChange)
            }
        }
    }

    func testForeignTransientUIOutranksOtherLeases() {
        let engine = FocusPolicyEngine()
        engine.beginLease(
            owner: .nativeAppSwitch,
            reason: "app_switch",
            suppressesFocusFollowsMouse: true,
            duration: nil
        )
        engine.beginLease(
            owner: .foreignTransientUI,
            reason: "foreign_menu",
            suppressesFocusFollowsMouse: true,
            duration: nil
        )

        XCTAssertEqual(engine.activeLease?.owner, .foreignTransientUI)
    }

    func testStatusPanelSuppressesAutomaticFocusWithoutBlockingActivationObservations() {
        let engine = FocusPolicyEngine()
        engine.beginLease(owner: .statusPanel, reason: "status_panel", duration: nil)

        XCTAssertFalse(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
        XCTAssertFalse(engine.evaluate(.managedFocusRecovery).allowsFocusChange)
        XCTAssertEqual(engine.evaluate(.managedFocusRecovery).reason, "status_panel")
        XCTAssertTrue(engine.evaluate(.windowFronting).allowsFocusChange)
        for source: ActivationEventSource in [
            .workspaceDidActivateApplication,
            .focusedWindowChanged
        ] {
            XCTAssertTrue(engine.evaluate(.managedAppActivation(source: source)).allowsFocusChange)
        }

        engine.endLease(owner: .statusPanel)

        XCTAssertTrue(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
        XCTAssertTrue(engine.evaluate(.managedFocusRecovery).allowsFocusChange)
    }

    func testScreenshotSelectionSuppressesOnlyFocusFollowsMouse() {
        let engine = FocusPolicyEngine()
        var selectionActive = true
        engine.screenshotSelectionActiveProvider = { selectionActive }

        XCTAssertFalse(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
        XCTAssertTrue(engine.evaluate(.managedFocusRecovery).allowsFocusChange)
        XCTAssertTrue(engine.evaluate(.windowFronting).allowsFocusChange)
        XCTAssertTrue(
            engine.evaluate(.managedAppActivation(source: .workspaceDidActivateApplication))
                .allowsFocusChange
        )

        selectionActive = false

        XCTAssertTrue(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
    }

    func testStatusPanelAndNativeMenuLeasesEndIndependently() {
        let engine = FocusPolicyEngine()
        engine.beginLease(owner: .nativeMenu, reason: "menu_anywhere", duration: nil)
        engine.beginLease(owner: .statusPanel, reason: "status_panel", duration: nil)

        engine.endLease(owner: .statusPanel)

        XCTAssertEqual(engine.activeLease?.owner, .nativeMenu)
        XCTAssertFalse(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
        XCTAssertFalse(
            engine.evaluate(.managedAppActivation(source: .workspaceDidActivateApplication))
                .allowsFocusChange
        )
        XCTAssertTrue(engine.evaluate(.managedFocusRecovery).allowsFocusChange)

        engine.beginLease(owner: .statusPanel, reason: "status_panel", duration: nil)
        engine.endLease(owner: .nativeMenu)

        XCTAssertEqual(engine.activeLease?.owner, .statusPanel)
        XCTAssertFalse(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
        XCTAssertFalse(engine.evaluate(.managedFocusRecovery).allowsFocusChange)
        XCTAssertTrue(
            engine.evaluate(.managedAppActivation(source: .workspaceDidActivateApplication))
                .allowsFocusChange
        )

        engine.endLease(owner: .statusPanel)

        XCTAssertNil(engine.activeLease)
        XCTAssertTrue(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
        XCTAssertTrue(engine.evaluate(.managedFocusRecovery).allowsFocusChange)
    }

    func testStatusPanelAllowsActivationFactResolution() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMStatusPanelActivationTests")
        let pid: pid_t = 646_001
        var resolvedPids: [pid_t] = []
        controller.factResolver.factProvider = {
            resolvedPids.append($0)
            return nil
        }
        controller.hasStartedServices = true
        controller.focusPolicyEngine.beginLease(owner: .statusPanel, reason: "status_panel", duration: nil)

        controller.axEventHandler.handleAppActivation(pid: pid, source: .workspaceDidActivateApplication)

        XCTAssertEqual(resolvedPids, [pid])
        XCTAssertTrue(controller.workspaceManager.nativeFocusOwner.isExternal)
        XCTAssertTrue(controller.shouldSuppressManagedFocusRecovery)
    }

    func testExpiredTimedLeasesPruneLazilyOnEvaluateAndQueries() {
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        let engine = FocusPolicyEngine(nowProvider: { now })
        engine.screenshotSelectionActiveProvider = { false }
        let ledger = IntentLedger()
        let wheel = DeadlineWheel()
        wheel.sleepUntil = { _ in throw CancellationError() }
        defer { wheel.stop() }
        engine.intentLedger = ledger
        engine.deadlineWheel = wheel

        var leaseChanges: [FocusPolicyLeaseOwner?] = []
        engine.onLeaseChanged = { leaseChanges.append($0?.owner) }

        engine.beginLease(
            owner: .nativeAppSwitch,
            reason: "app_switch",
            suppressesFocusFollowsMouse: true,
            duration: 0.35
        )
        XCTAssertTrue(engine.hasLease(owner: .nativeAppSwitch))
        XCTAssertEqual(engine.activeLease?.owner, .nativeAppSwitch)
        XCTAssertFalse(engine.evaluate(.focusFollowsMouse).allowsFocusChange)

        // Advance past expiration without firing DeadlineWheel.
        now = now.addingTimeInterval(0.36)

        XCTAssertTrue(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
        XCTAssertFalse(engine.hasLease(owner: .nativeAppSwitch))
        XCTAssertNil(engine.activeLease)
        XCTAssertEqual(leaseChanges, [.nativeAppSwitch, nil])
        XCTAssertEqual(ledger.entries.last?.phase, .expired)
    }

    func testResetClearsActiveLeasesAndCancelsLeaseIntents() {
        let engine = FocusPolicyEngine()
        engine.screenshotSelectionActiveProvider = { false }
        let ledger = IntentLedger()
        let wheel = DeadlineWheel()
        wheel.sleepUntil = { _ in throw CancellationError() }
        defer { wheel.stop() }
        engine.intentLedger = ledger
        engine.deadlineWheel = wheel

        var leaseChanges: [FocusPolicyLeaseOwner?] = []
        engine.onLeaseChanged = { leaseChanges.append($0?.owner) }

        engine.beginLease(owner: .nativeMenu, reason: "menu_anywhere", duration: 1.0)
        engine.beginLease(owner: .statusPanel, reason: "status_panel", duration: nil)
        XCTAssertEqual(engine.activeLease?.owner, .nativeMenu)

        engine.reset()

        XCTAssertNil(engine.activeLease)
        XCTAssertFalse(engine.hasLease(owner: .nativeMenu))
        XCTAssertFalse(engine.hasLease(owner: .statusPanel))
        XCTAssertTrue(engine.evaluate(.focusFollowsMouse).allowsFocusChange)
        XCTAssertTrue(engine.evaluate(.managedFocusRecovery).allowsFocusChange)
        XCTAssertEqual(leaseChanges, [.nativeMenu, nil])
        XCTAssertEqual(ledger.entries.last?.phase, .cancelled)
    }
}
