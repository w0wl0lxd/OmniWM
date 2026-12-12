// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class InputWorldStateEdgeCaseTests: XCTestCase {
    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-13

    func testExternalWindowSwitcherFlagsChangedCommitSchedulesTapRelease() async throws {
        let center = HotkeyCenter()
        var createdPort: CFMachPort?
        let generation = center.beginExternalWindowSwitcherSession(holding: .maskCommand) { _, _, _, _, _, _ in
            let port = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil)
            createdPort = port
            return port
        }
        XCTAssertNotNil(generation)
        XCTAssertNotNil(createdPort)
        XCTAssertNotNil(center.externalWindowSwitcherTap)

        let event = try XCTUnwrap(CGEvent(source: nil))
        event.type = .flagsChanged
        event.flags = []

        _ = center.handleWindowSwitcherEvent(type: .flagsChanged, event: event, source: .external)
        XCTAssertFalse(center.windowSwitcherInput.holdsKeyboard(for: .external))

        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }

        XCTAssertNil(center.externalWindowSwitcherTap)
        XCTAssertNil(center.externalWindowSwitcherRunLoopSource)
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-11

    func testHyperTriggerStateMachineInjectsOnOtherMouseButtonsForAllTriggerKinds() {
        var keyTrigger = HyperTriggerStateMachine(trigger: .key(UInt32(kVK_F13)), capsLockRemapped: false)
        XCTAssertEqual(keyTrigger.handleKeyDown(UInt32(kVK_F13)), .suppress)
        XCTAssertEqual(keyTrigger.handleMouseDown(3), .inject)
        XCTAssertEqual(keyTrigger.handleMouseUp(3), .inject)

        var modifierTrigger = HyperTriggerStateMachine(trigger: .key(UInt32(kVK_Control)), capsLockRemapped: false)
        XCTAssertEqual(
            modifierTrigger.handleFlagsChanged(
                keyCode: UInt32(kVK_Control),
                rawFlags: UInt64(NX_DEVICELCTLKEYMASK)
            ),
            .suppress
        )
        XCTAssertEqual(modifierTrigger.handleMouseDown(4), .inject)
        XCTAssertEqual(modifierTrigger.handleMouseUp(4), .inject)

        var mouseTrigger = HyperTriggerStateMachine(trigger: .mouseButton(4), capsLockRemapped: false)
        XCTAssertEqual(mouseTrigger.handleMouseDown(4), .suppress)
        XCTAssertEqual(mouseTrigger.handleMouseDown(3), .inject)
        XCTAssertEqual(mouseTrigger.handleMouseUp(3), .inject)
        XCTAssertEqual(mouseTrigger.handleMouseUp(4), .suppress)
        XCTAssertFalse(mouseTrigger.isActive)
    }

    func testMouseHyperTriggerReleasesWhenButtonIsCapturedBeforeMouseUp() throws {
        let center = HotkeyCenter()
        center.carbonRegistrations.syntheticRegistrationCounts = .init()
        center.updateBindings([], systemHyperTrigger: .none)
        center.start()
        defer { center.stop() }
        center.hyperTrigger = HyperTriggerStateMachine(trigger: .mouseButton(4), capsLockRemapped: false)
        var captured = false
        center.isMouseButtonCaptured = { button in button == 4 && captured }

        let downEvent = try XCTUnwrap(CGEvent(
            mouseEventSource: nil,
            mouseType: .otherMouseDown,
            mouseCursorPosition: .zero,
            mouseButton: .center
        ))
        downEvent.setIntegerValueField(.mouseEventButtonNumber, value: 4)
        XCTAssertNil(center.handleHyperTriggerEvent(type: .otherMouseDown, event: downEvent))
        XCTAssertTrue(center.isHyperTriggerActive)

        captured = true
        let upEvent = try XCTUnwrap(CGEvent(
            mouseEventSource: nil,
            mouseType: .otherMouseUp,
            mouseCursorPosition: .zero,
            mouseButton: .center
        ))
        upEvent.setIntegerValueField(.mouseEventButtonNumber, value: 4)
        let returned = center.handleHyperTriggerEvent(type: .otherMouseUp, event: upEvent)

        XCTAssertNotNil(returned)
        XCTAssertFalse(center.isHyperTriggerActive)
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-20

    func testBeginModifierMouseResizeSetsOwnsRightResizePressSynchronouslyOnMain() throws {
        let host = CrossDisplayDragTests()
        let base = try host.makeFixture([.niri], sourceOrientation: .horizontal)
        addTeardownBlock { @MainActor in
            base.controller.hasStartedServices = false
            base.handler.cleanup()
            base.controller.layoutRefreshController.resetState()
            base.controller.axManager.cleanup()
            base.controller.surfaceReconciler.cleanup()
        }
        base.controller.settings.gestures.mouseResizeModifier = .option
        base.controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        base.handler.pressedMouseButtonsProvider = { MouseEventHandler.MouseButton.right.pressedMask }
        let first = host.addWindow(Int(CGWindowID.max), to: base.source, pid: 965_921, base)
        let target = host.addWindow(Int(CGWindowID.max) - 1, to: base.source, pid: 965_921, base)
        base.manager.setCachedConstraints(.unconstrained, for: first)
        base.manager.setCachedConstraints(.unconstrained, for: target)
        XCTAssertTrue(base.manager.confirmManagedFocus(first, in: base.source, activateWorkspaceOnMonitor: false))
        base.layout()

        let frame = try XCTUnwrap(base.niriNode(target)?.renderedFrame ?? base.frame(target))
        let start = CGPoint(x: (frame.maxX + frame.midX) / 2, y: (frame.maxY + frame.midY) / 2)

        XCTAssertFalse(base.handler.inputTapThread.filterSnapshot.ownsRightResizePress)
        XCTAssertTrue(base.handler.beginModifierMouseResize(
            at: start,
            modifiers: .maskAlternate,
            windowIdUnderPointer: target.windowId
        ))
        XCTAssertTrue(base.handler.inputTapThread.filterSnapshot.ownsRightResizePress)

        base.handler.inputTapThread.clearRightResizePress()
        XCTAssertFalse(base.handler.inputTapThread.filterSnapshot.ownsRightResizePress)
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-21

    func testSecureInputMonitorDeinitUnregistersActiveSession() {
        var unregistered: [(CGSEventType, UInt32)] = []
        do {
            let monitor = SecureInputMonitor()
            monitor.secureInputStateProviderForTests = { false }
            monitor.registerNotification = { _, _ in true }
            monitor.unregisterNotification = { event, session in
                unregistered.append((event, session))
                return true
            }
            monitor.start { _ in }
            XCTAssertTrue(monitor.isSubscribed)
        }
        XCTAssertEqual(unregistered.count, 2)
    }

    func testWorkspaceBarRevealMonitorAndAutoHideDelaysDeinitCancelPendingTasks() async throws {
        let revealSleeper = ManualSleeper()
        let revealTask: Task<Void, Never>
        var revealCallbacks: [Bool] = []
        do {
            let monitor = WorkspaceBarRevealMonitor(modifier: .option, holdMilliseconds: 50) {
                try await revealSleeper.sleep(for: $0)
            }
            monitor.onRevealChanged = { revealCallbacks.append($0) }
            monitor.handleFlagsChanged(rawFlags: CGEventFlags.maskAlternate.rawValue)
            revealTask = try XCTUnwrap(monitor.holdTask)
            await revealSleeper.waitForPendingSleeps(1)
        }
        await revealTask.value
        XCTAssertEqual(revealSleeper.pendingCount, 0)
        XCTAssertTrue(revealCallbacks.isEmpty)

        let autoHideSleeper = ManualSleeper()
        let delayTask: Task<Void, Never>
        var fired = false
        do {
            let delays = WorkspaceBarAutoHideDelays()
            delays.sleep = { try await autoHideSleeper.sleep(for: $0) }
            let monitorID = Monitor.ID(displayId: 77)
            delays.schedule(revealing: true, for: monitorID, afterMilliseconds: 50) {
                fired = true
            }
            delayTask = try XCTUnwrap(delays.pending[monitorID]?.task)
            await autoHideSleeper.waitForPendingSleeps(1)
        }
        await delayTask.value
        XCTAssertEqual(autoHideSleeper.pendingCount, 0)
        XCTAssertFalse(fired)
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-01 & -02

    func testIntentRekeyUpdatesAppRevealFocusFingerprintAndSameAppCloseProbe() throws {
        let ledger = IntentLedger()
        let wsID = WorkspaceDescriptor.ID()
        let revealTarget = WindowToken(pid: 100, windowId: 1)
        let oldFocused = WindowToken(pid: 200, windowId: 2)
        let newFocused = WindowToken(pid: 200, windowId: 22)
        let oldObserved = WindowToken(pid: 200, windowId: 3)
        let newObserved = WindowToken(pid: 200, windowId: 33)

        let fingerprint = AppRevealFocusFingerprint(
            selectedManagedToken: oldFocused,
            pendingFocusedToken: oldFocused,
            pendingFocusedWorkspaceId: wsID,
            nativeFocusOwner: .managed(oldFocused),
            interactionMonitorId: nil,
            activeWorkspaceIdsByMonitor: [:]
        )
        let revealIntent = ledger.beginAppRevealFocus(
            token: revealTarget,
            workspaceId: wsID,
            handleIdentity: ObjectIdentifier(NSObject()),
            pendingApps: [100: 1],
            focusFingerprint: fingerprint
        )
        let probeIntent = ledger.registerSameAppCloseProbe(SameAppCloseProbePayload(
            focusedToken: oldFocused,
            observedToken: oldObserved,
            source: .focusedWindowChanged,
            observationGeneration: 7
        ))

        ledger.rekey(from: oldFocused, to: newFocused)
        ledger.rekey(from: oldObserved, to: newObserved)

        let updatedReveal = try XCTUnwrap(ledger.openIntent(id: revealIntent.id))
        guard case let .appRevealFocus(revealPayload) = updatedReveal.kind else {
            return XCTFail("Expected appRevealFocus payload")
        }
        XCTAssertEqual(revealPayload.token, revealTarget)
        XCTAssertEqual(revealPayload.focusFingerprint.selectedManagedToken, newFocused)
        XCTAssertEqual(revealPayload.focusFingerprint.pendingFocusedToken, newFocused)
        XCTAssertEqual(revealPayload.focusFingerprint.nativeFocusOwner, .managed(newFocused))

        let updatedProbe = try XCTUnwrap(ledger.openSameAppCloseProbe())
        XCTAssertEqual(updatedProbe.intent.id, probeIntent.id)
        XCTAssertEqual(updatedProbe.payload.focusedToken, newFocused)
        XCTAssertEqual(updatedProbe.payload.observedToken, newObserved)
    }

    func testFinishManagedWindowIdentityRebindCancelsRekeyedSameAppCloseProbeIntent() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMCloseProbeRebind")
        defer {
            controller.eventIntake.close()
            controller.deadlineWheel.stop()
        }
        let workspaceId = try XCTUnwrap(
            WindowAdmissionTestSupport.workspace(named: "81", layoutType: .niri, controller: controller)
        )
        let oldToken = WindowToken(pid: 81_001, windowId: 81_101)
        let newToken = WindowToken(pid: 81_001, windowId: 81_102)
        let observedToken = WindowToken(pid: 81_001, windowId: 81_103)
        let oldAXRef = WindowAdmissionTestSupport.track(oldToken, in: workspaceId, controller: controller)
        let newAXRef = WindowAdmissionTestSupport.axRef(for: newToken)
        _ = WindowAdmissionTestSupport.track(observedToken, in: workspaceId, controller: controller)

        let probeIntent = controller.intentLedger.registerSameAppCloseProbe(SameAppCloseProbePayload(
            focusedToken: oldToken,
            observedToken: observedToken,
            source: .focusedWindowChanged,
            observationGeneration: 1
        ))

        let rekeyedEntry = try XCTUnwrap(controller.axEventHandler.commitManagedWindowIdentityRebind(
            from: oldToken,
            to: newToken,
            axRef: newAXRef,
            managedReplacementMetadata: nil
        ))
        let rekeyedProbe = try XCTUnwrap(controller.intentLedger.openSameAppCloseProbe())
        XCTAssertEqual(rekeyedProbe.intent.id, probeIntent.id)
        XCTAssertEqual(rekeyedProbe.payload.focusedToken, newToken)

        let rebind = ManagedWindowIdentityRebind(
            oldWindow: AXManagedWindowIdentity(token: oldToken, axRef: oldAXRef),
            newWindow: AXManagedWindowIdentity(token: newToken, axRef: newAXRef),
            managedReplacementMetadata: nil,
            admissionHints: nil,
            sizeConstraints: nil,
            minimizedAttribute: nil
        )
        controller.axEventHandler.finishManagedWindowIdentityRebind(
            rebind: rebind,
            entry: rekeyedEntry,
            windowId: UInt32(newToken.windowId),
            directPreparedSubscriptionRetainCount: nil
        )

        XCTAssertNil(controller.intentLedger.openSameAppCloseProbe())
    }

    func testIntentLedgerRekeyPreservesPendingRequiredDeferredRetryRaise() throws {
        let ledger = IntentLedger()
        let wsID = WorkspaceDescriptor.ID()
        let oldToken = WindowToken(pid: 300, windowId: 10)
        let newToken = WindowToken(pid: 300, windowId: 11)

        let request = ledger.beginManagedRequest(token: oldToken, workspaceId: wsID)
        ledger.enableDeferredRetryRaise(for: request, required: true, landing: true)

        ledger.rekey(from: oldToken, to: newToken)

        let rekeyedRequest = try XCTUnwrap(ledger.activeManagedRequest(requestId: request.requestId))
        XCTAssertEqual(rekeyedRequest.token, newToken)
        XCTAssertTrue(ledger.defersRetryRaise(for: rekeyedRequest, requiringLandingCoverage: true))
        XCTAssertNotNil(ledger.beginDeferredRetryRaise(for: rekeyedRequest))
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-06

    func testCreateWorkspaceDeduplicatesExistingNormalizedNameAndStoreDescriptorMaintainsIndex() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMWorkspaceCatalogDedup-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false),
            runtimeState: RuntimeStateStore(directory: directory.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: false
        )
        let manager = WorkspaceManager(settings: settings)
        let monitor = Monitor(
            id: .init(displayId: 91_200),
            displayId: 91_200,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            hasNotch: false,
            name: "Dedup Monitor"
        )
        manager.applyMonitorConfigurationChange([monitor])

        let first = try XCTUnwrap(manager.createWorkspace(named: "1", requiresConfiguration: false))
        let countBefore = manager.workspaces.count
        let duplicate = try XCTUnwrap(manager.createWorkspace(named: "1", requiresConfiguration: false))

        XCTAssertEqual(duplicate, first)
        XCTAssertEqual(manager.workspaces.count, countBefore)

        let catalog = WorkspaceCatalog()
        var descriptor = WorkspaceDescriptor(name: "1")
        catalog.insertWorkspace(descriptor)
        descriptor.name = "2"
        catalog.storeDescriptor(descriptor)

        XCTAssertNil(catalog.workspaceId(named: "1"))
        XCTAssertEqual(catalog.workspaceId(named: "2"), descriptor.id)
        XCTAssertEqual(catalog.sortedWorkspaces().map(\.name), ["2"])
    }
}
