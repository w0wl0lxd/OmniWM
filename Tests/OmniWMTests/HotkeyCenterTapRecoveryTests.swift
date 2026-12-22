// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class HotkeyCenterTapRecoveryTests: XCTestCase {
    private func makeFakeTap() throws -> CFMachPort {
        try XCTUnwrap(CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil))
    }

    private func makeDummyEvent() throws -> CGEvent {
        try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_A), keyDown: true))
    }

    private final class MutableFlag {
        var value: Bool
        init(_ value: Bool) {
            self.value = value
        }
    }

    private func configureBindings(on center: HotkeyCenter) {
        center.updateBindings(
            [
                HotkeyBinding(
                    id: "focus.left",
                    command: .focus(.left),
                    trigger: .unassigned,
                    modeKey: KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: 0)
                )
            ],
            systemHyperTrigger: .key(UInt32(kVK_F18))
        )
    }

    private func attachFakeHyperTap(_ tap: CFMachPort, to center: HotkeyCenter) {
        center.hyperTriggerTap = tap
        center.hyperTrigger = HyperTriggerStateMachine(
            trigger: .key(UInt32(kVK_F18)),
            capsLockRemapped: false
        )
    }

    private func makeConfiguredCenter(
        tap: CFMachPort,
        tapEnabled: MutableFlag,
        secureInput: MutableFlag,
        workspaceCenter: NotificationCenter = NotificationCenter(),
        distributedCenter: NotificationCenter = NotificationCenter(),
        started: Bool = false,
        onTapEnablementChanged: ((Bool) -> Void)? = nil
    ) -> HotkeyCenter {
        let center = HotkeyCenter()
        center.lifecycleWorkspaceNotificationCenter = workspaceCenter
        center.lifecycleDistributedNotificationCenter = distributedCenter
        center.isSecureEventInputEnabled = { secureInput.value }
        center.tapIsEnabledQuery = { _ in tapEnabled.value }
        center.tapEnablementController = { _, enable in
            tapEnabled.value = enable
            onTapEnablementChanged?(enable)
        }
        if started {
            // Start with an empty configuration so start() installs lifecycle observers and sets
            // isRunning = true without creating a live WindowServer CGEventTap or invalidating tap.
            center.start()
            center.keyboardModeTable = KeyboardModeTable(bindings: [
                HotkeyBinding(
                    id: "focus.left",
                    command: .focus(.left),
                    trigger: .unassigned,
                    modeKey: KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: 0)
                )
            ])
            center.windowSwitcherEnabled = true
            attachFakeHyperTap(tap, to: center)
        } else {
            configureBindings(on: center)
            attachFakeHyperTap(tap, to: center)
        }
        return center
    }

    func testTapDisabledByUserInputReenablesImmediatelyWhenSecureInputIsNotActive() throws {
        let tap = try makeFakeTap()
        let tapEnabled = MutableFlag(false)
        let secureInput = MutableFlag(false)
        let center = makeConfiguredCenter(tap: tap, tapEnabled: tapEnabled, secureInput: secureInput)
        defer { center.stopHyperTriggerTap() }

        _ = center.hyperTrigger.handleKeyDown(UInt32(kVK_F18))
        center.suppressedHotkeyKeyCodes.insert(UInt32(kVK_ANSI_H))
        XCTAssertTrue(center.isHyperTriggerActive)

        _ = center.handleHyperTriggerEvent(type: .tapDisabledByUserInput, event: try makeDummyEvent())

        XCTAssertTrue(tapEnabled.value)
        XCTAssertFalse(center.isHyperTriggerActive)
        XCTAssertTrue(center.suppressedHotkeyKeyCodes.isEmpty)
    }

    func testTapDisabledByUserInputStaysDisabledDuringSecureInputAndRecoversWhenCleared() async throws {
        let tap = try makeFakeTap()
        let tapEnabled = MutableFlag(true)
        let secureInput = MutableFlag(true)
        let sleeper = ManualMultitouchSleeper()
        let center = makeConfiguredCenter(tap: tap, tapEnabled: tapEnabled, secureInput: secureInput)
        center.secureInputRecoverySleep = { duration in
            try await sleeper.sleep(for: duration)
        }
        defer {
            center.cancelSecureInputRecovery()
            center.stopHyperTriggerTap()
        }

        _ = center.handleHyperTriggerEvent(type: .tapDisabledByUserInput, event: try makeDummyEvent())
        XCTAssertFalse(tapEnabled.value)

        try await sleeper.waitForRequests(1)
        secureInput.value = false
        try await sleeper.resumeNext()
        await Task.yield()

        XCTAssertTrue(tapEnabled.value)
        await sleeper.resumeAll()
    }

    func testScreenLockDoesNotStartSecureInputPollingAndCancelsExistingPollingUntilUnlock() async throws {
        let tap = try makeFakeTap()
        let tapEnabled = MutableFlag(true)
        let secureInput = MutableFlag(true)
        let sleeper = ManualMultitouchSleeper()
        let center = makeConfiguredCenter(tap: tap, tapEnabled: tapEnabled, secureInput: secureInput)
        center.secureInputRecoverySleep = { duration in
            try await sleeper.sleep(for: duration)
        }
        defer {
            center.cancelSecureInputRecovery()
            center.stopHyperTriggerTap()
        }

        // Active SecureInput while unlocked starts recovery polling.
        center.updateEventTapEnablement()
        XCTAssertFalse(tapEnabled.value)
        try await sleeper.waitForRequests(1)
        XCTAssertEqual(sleeper.pendingCount, 1)

        // Screen lock cancels recovery polling so it does not wake MainActor at 4 Hz while locked.
        center.handleScreenLockNotification()
        await Task.yield()
        XCTAssertEqual(sleeper.pendingCount, 0)
        XCTAssertEqual(sleeper.requestedDurations.count, 1)

        // Unlocking while SecureInput is still active resumes recovery polling.
        center.handleScreenUnlockNotification()
        try await sleeper.waitForRequests(2)
        secureInput.value = false
        try await sleeper.resumeNext()
        await Task.yield()

        XCTAssertTrue(tapEnabled.value)
        await sleeper.resumeAll()
    }

    func testBlockedSystemStatePreventsArmingKeyboardModesAndExternalSwitcher() throws {
        let tap = try makeFakeTap()
        let tapEnabled = MutableFlag(true)
        let secureInput = MutableFlag(false)
        let center = HotkeyCenter()
        center.lifecycleWorkspaceNotificationCenter = NotificationCenter()
        center.lifecycleDistributedNotificationCenter = NotificationCenter()
        center.isSecureEventInputEnabled = { secureInput.value }
        center.tapIsEnabledQuery = { _ in tapEnabled.value }
        center.tapEnablementController = { _, enable in tapEnabled.value = enable }
        center.start()
        defer {
            center.stopHyperTriggerTap()
            center.stop()
        }

        center.keyboardModeTable = KeyboardModeTable(bindings: [
            HotkeyBinding(
                id: "focus.left",
                command: .focus(.left),
                trigger: .unassigned,
                modeKey: KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: 0)
            )
        ])
        center.windowSwitcherEnabled = true
        attachFakeHyperTap(tap, to: center)

        XCTAssertTrue(center.canArmKeyboardMode)
        secureInput.value = true
        center.updateEventTapEnablement()
        XCTAssertFalse(center.canArmKeyboardMode)
        XCTAssertFalse(center.performKeyboardModeCommand(.toggleWindowMode))
        let externalTap = try makeFakeTap()
        defer { CFMachPortInvalidate(externalTap) }
        XCTAssertNil(center.beginExternalWindowSwitcherSession(holding: .maskAlternate) { _, _, _, _, _, _ in
            externalTap
        })
    }

    func testSleepAndWakeResetTransientStateAndReconcileTapEnablement() throws {
        let tap = try makeFakeTap()
        let tapEnabled = MutableFlag(true)
        let secureInput = MutableFlag(false)
        let center = makeConfiguredCenter(
            tap: tap,
            tapEnabled: tapEnabled,
            secureInput: secureInput,
            started: true
        )
        defer {
            center.stopHyperTriggerTap()
            center.stop()
        }

        _ = center.hyperTrigger.handleKeyDown(UInt32(kVK_F18))
        center.suppressedHotkeyKeyCodes.insert(UInt32(kVK_ANSI_H))
        XCTAssertTrue(center.setKeyboardMode(.window))
        XCTAssertTrue(center.isHyperTriggerActive)
        XCTAssertEqual(center.keyboardModeKind, .window)

        center.handleSystemSleepNotification()

        XCTAssertFalse(center.isHyperTriggerActive)
        XCTAssertTrue(center.suppressedHotkeyKeyCodes.isEmpty)
        XCTAssertEqual(center.keyboardModeKind, .normal)
        XCTAssertFalse(tapEnabled.value)

        // Simulate tap still disabled by WindowServer across wake without a SecureInput notification.
        center.handleSystemWakeNotification()
        XCTAssertTrue(tapEnabled.value)
        XCTAssertTrue(CFMachPortIsValid(tap))

        // Subsequent normal keystroke must pass through without injected Hyper flags.
        let normalKey = try makeDummyEvent()
        normalKey.flags = []
        let returned = center.handleHyperTriggerEvent(type: .keyDown, event: normalKey)
        XCTAssertNotNil(returned)
        XCTAssertEqual(normalKey.flags, [])
    }

    func testScreenLockAndUnlockResetTransientStateAndReconcileTapEnablement() throws {
        let tap = try makeFakeTap()
        let tapEnabled = MutableFlag(true)
        let secureInput = MutableFlag(false)
        let center = makeConfiguredCenter(tap: tap, tapEnabled: tapEnabled, secureInput: secureInput)
        defer { center.stopHyperTriggerTap() }

        _ = center.hyperTrigger.handleKeyDown(UInt32(kVK_F18))
        center.suppressedHotkeyKeyCodes.insert(UInt32(kVK_ANSI_H))
        XCTAssertTrue(center.setKeyboardMode(.prefix(repeatDeadline: nil)))

        center.handleScreenLockNotification()

        XCTAssertFalse(center.isHyperTriggerActive)
        XCTAssertTrue(center.suppressedHotkeyKeyCodes.isEmpty)
        XCTAssertEqual(center.keyboardModeKind, .normal)
        XCTAssertFalse(tapEnabled.value)

        center.handleScreenUnlockNotification()
        XCTAssertTrue(tapEnabled.value)
    }

    func testLifecycleNotificationsFromCentersResetHyperAndReenableTap() async throws {
        let tap = try makeFakeTap()
        let tapEnabled = MutableFlag(true)
        let secureInput = MutableFlag(false)
        let workspaceCenter = NotificationCenter()
        let distributedCenter = NotificationCenter()
        var pendingTransition: (expected: Bool, expectation: XCTestExpectation)?
        let center = makeConfiguredCenter(
            tap: tap,
            tapEnabled: tapEnabled,
            secureInput: secureInput,
            workspaceCenter: workspaceCenter,
            distributedCenter: distributedCenter,
            started: true,
            onTapEnablementChanged: { enabled in
                if pendingTransition?.expected == enabled {
                    pendingTransition?.expectation.fulfill()
                    pendingTransition = nil
                }
            }
        )
        defer {
            center.stopHyperTriggerTap()
            center.stop()
        }

        _ = center.hyperTrigger.handleKeyDown(UInt32(kVK_F18))
        XCTAssertTrue(center.isHyperTriggerActive)

        let slept = expectation(description: "Tap disabled on sleep notification")
        pendingTransition = (false, slept)
        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        await fulfillment(of: [slept], timeout: failureBound)
        XCTAssertFalse(center.isHyperTriggerActive)
        XCTAssertFalse(tapEnabled.value)

        let woke = expectation(description: "Tap re-enabled on wake notification")
        pendingTransition = (true, woke)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await fulfillment(of: [woke], timeout: failureBound)
        XCTAssertTrue(tapEnabled.value)

        _ = center.hyperTrigger.handleKeyDown(UInt32(kVK_F18))
        let locked = expectation(description: "Tap disabled on screen lock notification")
        pendingTransition = (false, locked)
        distributedCenter.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        await fulfillment(of: [locked], timeout: failureBound)
        XCTAssertFalse(center.isHyperTriggerActive)
        XCTAssertFalse(tapEnabled.value)

        let unlocked = expectation(description: "Tap re-enabled on screen unlock notification")
        pendingTransition = (true, unlocked)
        distributedCenter.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        await fulfillment(of: [unlocked], timeout: failureBound)
        XCTAssertTrue(tapEnabled.value)
        XCTAssertTrue(CFMachPortIsValid(tap))
    }
}
