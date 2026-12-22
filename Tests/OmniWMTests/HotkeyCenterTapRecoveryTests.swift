// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import Foundation
@testable import OmniWM
import OmniWMAutomation
import OmniWMIPC
import XCTest

@MainActor
final class HotkeyCenterTapRecoveryTests: XCTestCase {
    private let hyperKey = UInt32(kVK_F18)
    private let modeKey = UInt32(kVK_ANSI_H)

    private final class FakeTap {
        var isEnabled = false
        var isSecureInputActive = false
        var enablementChanges: [Bool] = []
        var onEnablementChange: ((Bool) -> Void)?

        var operations: HotkeyTapOperations {
            HotkeyTapOperations(
                create: { _, _, _ in
                    self.isEnabled = true
                    return CFMachPortCreate(kCFAllocatorDefault, nil, nil, nil)
                },
                isEnabled: { _ in self.isEnabled },
                setEnabled: { _, enabled in
                    self.isEnabled = enabled
                    self.enablementChanges.append(enabled)
                    self.onEnablementChange?(enabled)
                },
                isSecureInputActive: { self.isSecureInputActive }
            )
        }
    }

    private func startCenter(
        tap: FakeTap,
        hyperTrigger: SystemHyperTrigger? = nil,
        sleeper: ManualMultitouchSleeper? = nil,
        sessionNotifications: NotificationCenter = NotificationCenter()
    ) throws -> HotkeyCenter {
        let center = if let sleeper {
            HotkeyCenter(sleep: { try await sleeper.sleep(for: $0) }, tapOverride: tap.operations)
        } else {
            HotkeyCenter(tapOverride: tap.operations)
        }
        center.tapLifecycle.sessionNotifications = sessionNotifications
        center.updateBindings(
            [
                HotkeyBinding(
                    id: "focus.left",
                    command: .focus(.left),
                    trigger: .unassigned,
                    modeKey: KeyBinding(keyCode: modeKey, modifiers: 0)
                )
            ],
            systemHyperTrigger: hyperTrigger ?? .key(hyperKey)
        )
        center.start()
        _ = try XCTUnwrap(center.hyperTriggerTap)
        return center
    }

    private func holdTransientInput(_ center: HotkeyCenter) {
        _ = center.hyperTrigger.handleKeyDown(hyperKey)
        center.suppressedHotkeyKeyCodes.insert(modeKey)
        XCTAssertTrue(center.performKeyboardModeCommand(.toggleWindowMode))
        XCTAssertTrue(center.isHyperTriggerActive)
        XCTAssertEqual(center.keyboardModeKind, .window)
    }

    private func assertNoTransientInput(_ center: HotkeyCenter, line: UInt = #line) {
        XCTAssertFalse(center.isHyperTriggerActive, line: line)
        XCTAssertTrue(center.suppressedHotkeyKeyCodes.isEmpty, line: line)
        XCTAssertEqual(center.keyboardModeKind, .normal, line: line)
    }

    private func reportTapDisabled(_ tap: FakeTap, to center: HotkeyCenter) throws {
        tap.isEnabled = false
        tap.enablementChanges = []
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(modeKey), keyDown: true))
        _ = center.handleHyperTriggerEvent(type: .tapDisabledByUserInput, event: event)
    }

    private func expectEnablement(_ enabled: Bool, of tap: FakeTap) -> XCTestExpectation {
        let changed = expectation(description: "Tap enabled: \(enabled)")
        tap.onEnablementChange = { [weak tap] value in
            guard value == enabled else { return }
            tap?.onEnablementChange = nil
            changed.fulfill()
        }
        return changed
    }

    func testUserInputDisableRestoresARequiredTap() throws {
        let tap = FakeTap()
        let center = try startCenter(tap: tap)
        defer { center.stop() }
        XCTAssertTrue(tap.isEnabled)
        holdTransientInput(center)

        try reportTapDisabled(tap, to: center)

        XCTAssertTrue(tap.isEnabled)
        XCTAssertEqual(tap.enablementChanges, [true])
        assertNoTransientInput(center)
    }

    func testUserInputDisableLeavesAnIdleModesOnlyTapUntouched() throws {
        let tap = FakeTap()
        let center = try startCenter(tap: tap, hyperTrigger: SystemHyperTrigger.none)
        defer { center.stop() }
        XCTAssertFalse(tap.isEnabled)

        try reportTapDisabled(tap, to: center)

        XCTAssertFalse(tap.isEnabled)
        XCTAssertEqual(tap.enablementChanges, [])
    }

    func testDisableDuringSecureInputRecoversOnceSecureInputEnds() async throws {
        let tap = FakeTap()
        let sleeper = ManualMultitouchSleeper()
        let center = try startCenter(tap: tap, sleeper: sleeper)
        defer { center.stop() }

        tap.isSecureInputActive = true
        try reportTapDisabled(tap, to: center)
        XCTAssertFalse(tap.isEnabled)
        XCTAssertEqual(tap.enablementChanges, [])

        try await sleeper.waitForRequests(1)
        try await sleeper.resumeNext()
        try await sleeper.waitForRequests(2)
        XCTAssertFalse(tap.isEnabled)

        tap.isSecureInputActive = false
        let recovered = expectEnablement(true, of: tap)
        try await sleeper.resumeNext()
        await fulfillment(of: [recovered], timeout: failureBound)
        XCTAssertTrue(tap.isEnabled)
        XCTAssertNil(center.tapLifecycle.secureInputRecovery)
        XCTAssertEqual(sleeper.requestedDurations, [.milliseconds(250), .milliseconds(250)])
    }

    func testObservedSecureInputRecoversWithoutPolling() throws {
        let tap = FakeTap()
        let center = try startCenter(tap: tap)
        defer { center.stop() }
        center.tapLifecycle.isSecureInputObserved = { true }

        tap.isSecureInputActive = true
        try reportTapDisabled(tap, to: center)
        XCTAssertFalse(tap.isEnabled)
        XCTAssertNil(center.tapLifecycle.secureInputRecovery)

        tap.isSecureInputActive = false
        center.resetTransientInputState()
        XCTAssertTrue(tap.isEnabled)
    }

    func testScreenLockStopsSecureInputPollingUntilUnlock() async throws {
        let tap = FakeTap()
        let sleeper = ManualMultitouchSleeper()
        let center = try startCenter(tap: tap, sleeper: sleeper)
        defer { center.stop() }

        tap.isSecureInputActive = true
        center.updateEventTapEnablement()
        XCTAssertFalse(tap.isEnabled)
        try await sleeper.waitForRequests(1)

        center.setEventTapBlock(.screenLock, active: true)
        XCTAssertNil(center.tapLifecycle.secureInputRecovery)
        center.updateEventTapEnablement()
        XCTAssertNil(center.tapLifecycle.secureInputRecovery)

        center.setEventTapBlock(.screenLock, active: false)
        XCTAssertNotNil(center.tapLifecycle.secureInputRecovery)
        XCTAssertFalse(tap.isEnabled)
        try await sleeper.waitForRequests(2)

        tap.isSecureInputActive = false
        center.updateEventTapEnablement()
        XCTAssertTrue(tap.isEnabled)
        XCTAssertNil(center.tapLifecycle.secureInputRecovery)
        await sleeper.resumeAll()
    }

    func testEachBlockReleasesInputAndKeepsTheTapOffUntilAllBlocksEnd() throws {
        let tap = FakeTap()
        let center = try startCenter(tap: tap)
        defer { center.stop() }
        holdTransientInput(center)

        center.setEventTapBlock(.systemSleep, active: true)
        assertNoTransientInput(center)
        XCTAssertFalse(tap.isEnabled)

        center.setEventTapBlock(.screenLock, active: true)
        center.setEventTapBlock(.systemSleep, active: false)
        XCTAssertFalse(tap.isEnabled)

        center.setEventTapBlock(.screenLock, active: false)
        XCTAssertTrue(tap.isEnabled)
        assertNoTransientInput(center)
    }

    func testBlockedTapRefusesKeyboardModesAndTheExternalSwitcher() throws {
        let tap = FakeTap()
        let center = try startCenter(tap: tap)
        defer { center.stop() }
        XCTAssertTrue(center.canArmKeyboardMode)

        func assertRefused(line: UInt = #line) {
            XCTAssertFalse(center.canArmKeyboardMode, line: line)
            XCTAssertFalse(center.performKeyboardModeCommand(.toggleWindowMode), line: line)
            var createdTap = false
            XCTAssertNil(center.beginExternalWindowSwitcherSession(holding: .maskAlternate) { _, _, _, _, _, _ in
                createdTap = true
                return nil
            }, line: line)
            XCTAssertFalse(createdTap, line: line)
        }

        tap.isSecureInputActive = true
        assertRefused()
        tap.isSecureInputActive = false
        XCTAssertTrue(center.canArmKeyboardMode)

        center.setEventTapBlock(.screenLock, active: true)
        assertRefused()
        center.setEventTapBlock(.screenLock, active: false)
        XCTAssertTrue(center.canArmKeyboardMode)
    }

    func testSessionSwitchNotificationsBlockAndRestoreTheTap() async throws {
        let tap = FakeTap()
        let notifications = NotificationCenter()
        let center = try startCenter(tap: tap, sessionNotifications: notifications)
        defer { center.stop() }
        holdTransientInput(center)

        let blocked = expectEnablement(false, of: tap)
        notifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        await fulfillment(of: [blocked], timeout: failureBound)
        XCTAssertFalse(tap.isEnabled)
        assertNoTransientInput(center)

        let restored = expectEnablement(true, of: tap)
        notifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        await fulfillment(of: [restored], timeout: failureBound)
        XCTAssertTrue(tap.isEnabled)
    }

    func testRestartKeepsOnlyTheScreenLockBlock() throws {
        let tap = FakeTap()
        let center = try startCenter(tap: tap)
        defer { center.stop() }
        center.setEventTapBlock(.systemSleep, active: true)
        center.setEventTapBlock(.screenLock, active: true)

        center.stop()
        center.start()

        XCTAssertEqual(center.tapLifecycle.blocks, .screenLock)
        XCTAssertFalse(tap.isEnabled)
        center.setEventTapBlock(.screenLock, active: false)
        XCTAssertTrue(tap.isEnabled)
    }

    func testControllerSleepAndLockEventsDriveTheTapBlocks() {
        let controller = InputControllerTestSupport.controller(for: self)
        let hotkeys = controller.hotkeys

        controller.eventInterpreter.handleIntakeEvent(StampedIntakeEvent(seq: 1, event: .systemSleep))
        XCTAssertEqual(hotkeys.tapLifecycle.blocks, .systemSleep)
        controller.eventInterpreter.handleIntakeEvent(StampedIntakeEvent(seq: 2, event: .systemWake))
        XCTAssertEqual(hotkeys.tapLifecycle.blocks, [])

        controller.isLockScreenActive = true
        XCTAssertEqual(hotkeys.tapLifecycle.blocks, .screenLock)
        controller.isLockScreenActive = false
        XCTAssertEqual(hotkeys.tapLifecycle.blocks, [])
    }
}
