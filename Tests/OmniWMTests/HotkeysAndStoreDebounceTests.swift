// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
final class HotkeysAndStoreDebounceTests: XCTestCase {
    func testRepeatAllowlistCoversNavigationMovementResizeAndWorkspaceStepping() {
        let allowed: [HotkeyCommand] = [
            .focus(.left),
            .focus(.down),
            .move(.right),
            .moveColumn(.left),
            .windowMovement(.down),
            .windowMovement(.upOrToWorkspaceUp),
            .focusNavigation(.downOrLeft),
            .focusNavigation(.upOrRight),
            .focusNavigation(.windowDownOrTop),
            .focusNavigation(.windowUpOrBottom),
            .focusNavigation(.windowOrWorkspaceDown),
            .focusNavigation(.windowOrWorkspaceUp),
            .sizing(.resizeContainerPrimarySpan(grow: true)),
            .sizing(.resizeWindowSecondarySpan(grow: false)),
            .dwindle(.resizeFocusedWindow(true)),
            .workspace(.next),
            .workspace(.previous),
            .workspace(.moveUp),
            .workspace(.moveDown),
            .column(.moveToWorkspaceUp),
            .column(.moveToWorkspaceDown),
            .windowMovement(.consumeOrExpelLeft),
            .windowMovement(.consumeOrExpelRight)
        ]
        for command in allowed {
            XCTAssertTrue(command.acceptsKeyRepeat, "\(command)")
        }
    }

    func testRepeatIsDroppedForOneShotToggleCloseAndJumpCommands() {
        let dropped: [HotkeyCommand] = [
            .windowState(.close),
            .windowState(.toggleFloating),
            .fullscreen(.managed),
            .fullscreen(.native),
            .openCommandPalette,
            .presentation(.overview),
            .monitorFocus(.next),
            .workspace(.toggleLayout),
            .workspace(.backAndForth),
            .workspace(.switchTo(2)),
            .column(.toggleTabbed),
            .sizing(.cycleSizeForward),
            .sizing(.undo),
            .focusNavigation(.previous),
            .focusNavigation(.columnFirst),
            .raiseAllFloatingWindows,
            .toggleFloatingFocus,
            .scratchpad(.toggle(0)),
            .openApp("com.apple.finder")
        ]
        for command in dropped {
            XCTAssertFalse(command.acceptsKeyRepeat, "\(command)")
        }
    }

    func testCarbonAutoRepeatIsBlockedForOneShotAndAllowedForRepeatableCommands() {
        let center = HotkeyCenter()
        var delivered: [HotkeyInvocation] = []
        center.onCommand = { delivered.append($0) }

        let toggleChord = KeyBinding(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(optionKey))
        let focusChord = KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(optionKey))
        let explicitRepeatChord = KeyBinding(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(optionKey))

        center.carbonRegistrations.recordRegistration(
            HotkeyPlannedRegistration(binding: toggleChord, command: .fullscreen(.managed)),
            id: 1
        )
        center.carbonRegistrations.recordRegistration(
            HotkeyPlannedRegistration(binding: focusChord, command: .focus(.left)),
            id: 2
        )
        center.carbonRegistrations.recordRegistration(
            HotkeyPlannedRegistration(
                binding: explicitRepeatChord,
                command: .monitorFocus(.next),
                repeatWhileHeld: true
            ),
            id: 3
        )

        let pressed = UInt32(kEventHotKeyPressed)
        let released = UInt32(kEventHotKeyReleased)

        center.handleCarbonHotkey(id: 1, kind: pressed)
        center.handleCarbonHotkey(id: 1, kind: pressed)
        center.handleCarbonHotkey(id: 1, kind: pressed)
        center.handleCarbonHotkey(id: 1, kind: released)

        center.handleCarbonHotkey(id: 2, kind: pressed)
        center.handleCarbonHotkey(id: 2, kind: pressed)
        center.handleCarbonHotkey(id: 2, kind: released)

        center.handleCarbonHotkey(id: 3, kind: pressed)
        center.handleCarbonHotkey(id: 3, kind: pressed)
        center.handleCarbonHotkey(id: 3, kind: released)

        XCTAssertEqual(delivered, [
            HotkeyInvocation(
                command: .fullscreen(.managed),
                trigger: PhysicalHotkeyTrigger(
                    keyCode: toggleChord.keyCode,
                    modifiers: toggleChord.modifiers,
                    isRepeat: false
                )
            ),
            HotkeyInvocation(
                command: .focus(.left),
                trigger: PhysicalHotkeyTrigger(
                    keyCode: focusChord.keyCode,
                    modifiers: focusChord.modifiers,
                    isRepeat: false
                )
            ),
            HotkeyInvocation(
                command: .focus(.left),
                trigger: PhysicalHotkeyTrigger(
                    keyCode: focusChord.keyCode,
                    modifiers: focusChord.modifiers,
                    isRepeat: true
                )
            ),
            HotkeyInvocation(
                command: .monitorFocus(.next),
                trigger: PhysicalHotkeyTrigger(
                    keyCode: explicitRepeatChord.keyCode,
                    modifiers: explicitRepeatChord.modifiers,
                    isRepeat: false
                )
            ),
            HotkeyInvocation(
                command: .monitorFocus(.next),
                trigger: PhysicalHotkeyTrigger(
                    keyCode: explicitRepeatChord.keyCode,
                    modifiers: explicitRepeatChord.modifiers,
                    isRepeat: true
                )
            )
        ])
    }

    func testRegistrationPlanKeepsFirstBindingOfThreeWayClash() {
        let shared = KeyBinding(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey))
        let unique = KeyBinding(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(optionKey))
        let bindings = [
            HotkeyBinding(id: "focus.up", command: .focus(.up), binding: unique),
            HotkeyBinding(id: "focus.left", command: .focus(.left), binding: shared),
            HotkeyBinding(id: "focus.right", command: .focus(.right), binding: shared),
            HotkeyBinding(id: "focus.down", command: .focus(.down), binding: shared)
        ]

        let plan = HotkeyCenter.registrationPlan(for: bindings)

        XCTAssertEqual(plan.registrations.map(\.command), [.focus(.up), .focus(.left)])
        XCTAssertEqual(
            plan.failures,
            [.focus(.right): .duplicateBinding, .focus(.down): .duplicateBinding]
        )
        XCTAssertEqual(plan.clashWinners, [.focus(.left)])
        XCTAssertEqual(HotkeyCenter.bindingFacts(for: bindings).map(\.route), [
            "carbon", "carbon", "unregistered(duplicateBinding)", "unregistered(duplicateBinding)"
        ])
    }

    func testRegistrationPlanKeepsFirstEntryWhenSameCommandRepeatsOnSharedChord() {
        let shared = KeyBinding(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey))
        let bindings = [
            HotkeyBinding(id: "focus.left.primary", command: .focus(.left), binding: shared),
            HotkeyBinding(id: "focus.left.duplicate", command: .focus(.left), binding: shared)
        ]

        let plan = HotkeyCenter.registrationPlan(for: bindings)

        XCTAssertEqual(plan.registrations.map(\.command), [.focus(.left)])
        XCTAssertEqual(plan.failures, [:])
        XCTAssertEqual(plan.clashWinners, [])
    }

    func testRuntimeStateStoreCoalescesSetterCallsInsideTwoSecondDebounce() async throws {
        let gate = SleepGate()
        let delays = Mutex<[Duration]>([])
        let calls = Mutex<[String?]>([])
        let store = RuntimeStateStore(
            directory: makeDirectory("runtime-debounce"),
            debounce: SaveDebounce(delay: .seconds(2)) { delay in
                delays.withLock { $0.append(delay) }
                await gate.wait()
            }
        ) { state, url in
            calls.withLock { $0.append(state.updaterSkippedReleaseTag) }
            try RuntimeStateStore.writeState(state, to: url)
        }

        for index in 0 ..< 50 {
            store.updaterSkippedReleaseTag = "tag-\(index)"
        }
        XCTAssertEqual(calls.withLock { $0 }, [])

        await gate.open()
        await store.waitForPendingSave()

        XCTAssertEqual(calls.withLock { $0 }, ["tag-49"])
        XCTAssertEqual(delays.withLock { $0 }, [.seconds(2)])
        XCTAssertEqual(store.writeCounter.totalWrites, 1)
    }

    func testRuntimeStateStoreSkipsIdenticalAndAlreadyPersistedState() async throws {
        let directory = makeDirectory("runtime-skip")
        let seed = RuntimeStateStore(directory: directory, deferSaves: false)
        seed.updaterSkippedReleaseTag = "kept"

        let calls = Mutex<Int>(0)
        let store = RuntimeStateStore(directory: directory, debounce: .immediate) { state, url in
            calls.withLock { $0 += 1 }
            try RuntimeStateStore.writeState(state, to: url)
        }

        store.scheduleSave()
        await store.waitForPendingSave()
        store.flushNow()
        XCTAssertEqual(calls.withLock { $0 }, 0)

        store.updaterSkippedReleaseTag = "changed"
        await store.waitForPendingSave()
        XCTAssertEqual(calls.withLock { $0 }, 1)

        store.updaterSkippedReleaseTag = "temporary"
        store.updaterSkippedReleaseTag = "changed"
        await store.waitForPendingSave()
        store.flushNow()

        XCTAssertEqual(calls.withLock { $0 }, 1)
        XCTAssertEqual(store.writeCounter.totalWrites, 1)
    }

    func testRuntimeStateStoreFlushNowCancelsPendingSleepAndResetsDebounceForNextEdit() async throws {
        let firstGate = SleepGate()
        let secondGate = SleepGate()
        let sleepCount = Mutex<Int>(0)
        let calls = Mutex<[String?]>([])
        let store = RuntimeStateStore(
            directory: makeDirectory("runtime-flush"),
            debounce: SaveDebounce(delay: .seconds(2)) { _ in
                let index = sleepCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if index == 1 {
                    await firstGate.wait()
                } else {
                    await secondGate.wait()
                }
            }
        ) { state, url in
            calls.withLock { $0.append(state.updaterSkippedReleaseTag) }
            try RuntimeStateStore.writeState(state, to: url)
        }

        store.updaterSkippedReleaseTag = "first"
        await firstGate.waitUntilWaiting()
        XCTAssertEqual(calls.withLock { $0 }, [])

        store.flushNow()
        XCTAssertEqual(calls.withLock { $0 }, ["first"])
        XCTAssertEqual(try persistedState(store).updaterSkippedReleaseTag, "first")

        // The next edit must start a fresh debounce window; releasing the old gate must not write it.
        store.updaterSkippedReleaseTag = "second"
        await secondGate.waitUntilWaiting()
        await firstGate.open()
        await Task.yield()
        XCTAssertEqual(calls.withLock { $0 }, ["first"])

        await secondGate.open()
        await store.waitForPendingSave()
        XCTAssertEqual(calls.withLock { $0 }, ["first", "second"])
        XCTAssertEqual(try persistedState(store).updaterSkippedReleaseTag, "second")
    }

    func testEventInterpreterSystemSleepFlushesSettingsAndRuntimeStateImmediately() async throws {
        let root = makeDirectory("sleep-flush")
        let settingsGate = SleepGate()
        let runtimeGate = SleepGate()
        let persistence = SettingsFilePersistence(
            directory: root.appendingPathComponent("config", isDirectory: true),
            startWatching: false,
            deferSaves: true,
            debounce: SaveDebounce(delay: .milliseconds(150)) { _ in await settingsGate.wait() }
        )
        let runtimeState = RuntimeStateStore(
            directory: root.appendingPathComponent("state", isDirectory: true),
            deferSaves: true,
            debounce: SaveDebounce(delay: .seconds(2)) { _ in await runtimeGate.wait() }
        )
        let settings = SettingsStore(
            persistence: persistence,
            runtimeState: runtimeState,
            autosaveEnabled: true
        )
        let controller = WMController(settings: settings)
        defer {
            controller.hotkeys.stop()
            controller.mouseEventHandler.cleanup()
            controller.layoutRefreshController.resetState()
        }
        let baselineSettingsWrites = persistence.writeCounter.totalWrites
        let baselineRuntimeWrites = runtimeState.writeCounter.totalWrites

        settings.gaps.size = 41
        runtimeState.updaterSkippedReleaseTag = "sleep-tag"
        XCTAssertEqual(persistence.writeCounter.totalWrites, baselineSettingsWrites)
        XCTAssertEqual(runtimeState.writeCounter.totalWrites, baselineRuntimeWrites)

        controller.eventInterpreter.handleIntakeEvent(StampedIntakeEvent(seq: 1, event: .systemSleep))

        XCTAssertEqual(persistence.writeCounter.totalWrites, baselineSettingsWrites + 1)
        XCTAssertEqual(runtimeState.writeCounter.totalWrites, baselineRuntimeWrites + 1)
        let persistedSettings = try SettingsLuauDocument(Data(contentsOf: persistence.fileURL)).export
        XCTAssertEqual(persistedSettings.gaps.size, 41)
        XCTAssertEqual(try persistedState(runtimeState).updaterSkippedReleaseTag, "sleep-tag")

        await settingsGate.open()
        await runtimeGate.open()
        await persistence.waitForPendingSave()
        await runtimeState.waitForPendingSave()
    }

    func testSettingsFilePersistenceCoalescesBurstDuring150msDebounce() async throws {
        let gate = SleepGate()
        let delays = Mutex<[Duration]>([])
        let root = makeDirectory("settings-debounce")
        let persistence = SettingsFilePersistence(
            directory: root.appendingPathComponent("config", isDirectory: true),
            startWatching: false,
            deferSaves: true,
            debounce: SaveDebounce(delay: .milliseconds(150)) { delay in
                delays.withLock { $0.append(delay) }
                await gate.wait()
            }
        )
        let settings = SettingsStore(
            persistence: persistence,
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: true
        )
        let baseline = persistence.writeCounter.totalWrites

        for index in 0 ..< 50 {
            settings.gaps.size = Double(index % 30 + 1)
        }
        settings.gaps.size = 37
        XCTAssertEqual(persistence.writeCounter.totalWrites, baseline)

        await gate.open()
        await persistence.waitForPendingSave()

        XCTAssertEqual(delays.withLock { $0 }, [.milliseconds(150)])
        XCTAssertEqual(persistence.writeCounter.totalWrites, baseline + 1)
        let persisted = try SettingsLuauDocument(Data(contentsOf: persistence.fileURL)).export
        XCTAssertEqual(persisted.gaps.size, 37)
    }

    func testSettingsFilePersistenceFlushNowWritesBeforeDebounceCompletes() async throws {
        let gate = SleepGate()
        let root = makeDirectory("settings-flush")
        let persistence = SettingsFilePersistence(
            directory: root.appendingPathComponent("config", isDirectory: true),
            startWatching: false,
            deferSaves: true,
            debounce: SaveDebounce(delay: .milliseconds(150)) { _ in await gate.wait() }
        )
        let settings = SettingsStore(
            persistence: persistence,
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: true
        )
        let baseline = persistence.writeCounter.totalWrites

        settings.gaps.size = 29
        XCTAssertEqual(persistence.writeCounter.totalWrites, baseline)

        XCTAssertTrue(persistence.flushNow())
        XCTAssertEqual(persistence.writeCounter.totalWrites, baseline + 1)
        let persisted = try SettingsLuauDocument(Data(contentsOf: persistence.fileURL)).export
        XCTAssertEqual(persisted.gaps.size, 29)

        await gate.open()
        await persistence.waitForPendingSave()
        XCTAssertEqual(persistence.writeCounter.totalWrites, baseline + 1)
    }

    func testWriteCounterReportsOnlyWritesInsideOneMinuteWindow() {
        let counter = PersistenceWriteCounter()
        let start = ContinuousClock.now
        counter.record(at: start)
        counter.record(at: start + .seconds(30))
        counter.record(at: start + .seconds(70))

        XCTAssertEqual(counter.totalWrites, 3)
        XCTAssertEqual(counter.writesInLastMinute(at: start + .seconds(70)), 2)
        XCTAssertEqual(counter.writesInLastMinute(at: start + .seconds(200)), 0)
    }

    private func makeDirectory(_ label: String) -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HotkeysAndStoreDebounceTests-\(label)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func persistedState(_ store: RuntimeStateStore) throws -> RuntimeState {
        try JSONDecoder().decode(RuntimeState.self, from: Data(contentsOf: store.fileURL))
    }
}

extension SaveDebounce {
    // Waits for nothing, so a deferred save runs on the next scheduler turn.
    static let immediate = SaveDebounce(delay: .zero, sleep: { _ in })
}

// A fake clock: every sleeper waits until the test opens the gate.
private actor SleepGate {
    private var isOpen = false
    private var hasWaiter = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        hasWaiter = true
        let pendingArrivals = arrivalWaiters
        arrivalWaiters = []
        for arrivalWaiter in pendingArrivals { arrivalWaiter.resume() }
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func waitUntilWaiting() async {
        if hasWaiter { return }
        await withCheckedContinuation { arrivalWaiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}
