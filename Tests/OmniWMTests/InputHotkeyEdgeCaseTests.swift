// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class InputHotkeyEdgeCaseTests: XCTestCase {
    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-14

    func testCapsLockHyperRemapperReturnsFalseOnReadFailureAndRetriesRestore() {
        var readFails = false
        var writeSucceeds = true
        var stored: Any?
        var writeCount = 0

        let remapper = CapsLockHyperRemapper(
            readUserKeyMappingResult: { readFails ? .failure : .value(stored) },
            writeUserKeyMapping: { value in
                writeCount += 1
                guard writeSucceeds else { return false }
                stored = value
                return true
            }
        )

        readFails = true
        XCTAssertFalse(remapper.apply())
        XCTAssertEqual(writeCount, 0)

        readFails = false
        XCTAssertTrue(remapper.apply())
        XCTAssertEqual(CapsLockHyperMapping.mappings(fromPropertyValue: stored), [CapsLockHyperMapping.omniMapping])

        writeSucceeds = false
        XCTAssertFalse(remapper.restore())
        XCTAssertEqual(CapsLockHyperMapping.mappings(fromPropertyValue: stored), [CapsLockHyperMapping.omniMapping])

        writeSucceeds = true
        XCTAssertTrue(remapper.restore())
        XCTAssertEqual(CapsLockHyperMapping.mappings(fromPropertyValue: stored), [])
        XCTAssertTrue(remapper.restore())
    }

    func testHotkeyCenterRetriesCapsLockRestoreAfterTransientFailure() {
        var allowWrite = true
        var stored: Any?
        let remapper = CapsLockHyperRemapper(
            readUserKeyMapping: { stored },
            writeUserKeyMapping: { value in
                guard allowWrite else { return false }
                stored = value
                return true
            }
        )
        var enabled = false
        var dummyPort: CFMachPort?
        let tapOverride = HotkeyTapOperations(
            create: { _, _, _ in
                let port = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil)
                dummyPort = port
                return port
            },
            isEnabled: { _ in enabled },
            setEnabled: { _, value in enabled = value }
        )

        let center = HotkeyCenter(tapOverride: tapOverride, capsLockHyperRemapper: remapper)
        center.updateBindings([], systemHyperTrigger: .key(UInt32(kVK_CapsLock)))
        center.start()

        XCTAssertNotNil(dummyPort)
        XCTAssertTrue(center.capsLockHyperRemapActive)
        XCTAssertEqual(CapsLockHyperMapping.mappings(fromPropertyValue: stored), [CapsLockHyperMapping.omniMapping])

        allowWrite = false
        center.updateBindings([], systemHyperTrigger: .none)
        XCTAssertTrue(center.capsLockHyperRemapActive)
        XCTAssertEqual(CapsLockHyperMapping.mappings(fromPropertyValue: stored), [CapsLockHyperMapping.omniMapping])

        allowWrite = true
        center.stop()
        XCTAssertFalse(center.capsLockHyperRemapActive)
        XCTAssertEqual(CapsLockHyperMapping.mappings(fromPropertyValue: stored), [])
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-12

    func testHeldTapKeysGuardsOutOfRangeKeyCodeWithoutTrapping() {
        var held = HeldTapKeys()
        let outOfRange = KeyBinding(
            keyCode: 128,
            modifiers: UInt32(optionKey),
            sidedModifiers: SidedModifiers(left: UInt32(optionKey))
        )

        held.record(outOfRange, command: .focus(.left), source: .sided, onRelease: true)

        XCTAssertTrue(held.suppressed.contains(128))
        XCTAssertTrue(held.isEmpty)
        XCTAssertTrue(held.hasSuppressedKeys)
        if case .suppress = held.keyDown(128, isRepeat: { true }) {} else {
            XCTFail("Expected out-of-range held key to stay suppressed while held")
        }
        if case .suppress = held.keyUp(128) {} else {
            XCTFail("Expected out-of-range keyUp to suppress and clear")
        }
        XCTAssertFalse(held.hasSuppressedKeys)
    }

    func testOutOfRangeKeyCodeIsRejectedByKeyboardModeTableAndSidedRegistrationPlan() {
        let outOfRangeModeKey = KeyBinding(keyCode: 128, modifiers: 0)
        let outOfRangeSided = KeyBinding(
            keyCode: 128,
            modifiers: UInt32(cmdKey),
            sidedModifiers: SidedModifiers(left: UInt32(cmdKey))
        )

        XCTAssertFalse(KeyboardModeTable.isSupported(outOfRangeModeKey))
        let table = KeyboardModeTable(bindings: [
            HotkeyBinding(id: "focus.left", command: .focus(.left), trigger: .unassigned, modeKey: outOfRangeModeKey)
        ])
        XCTAssertTrue(table.entries.isEmpty)
        XCTAssertEqual(table.failures[.focus(.left)], .unsupportedKey)

        let plan = HotkeyCenter.registrationPlan(for: [
            HotkeyBinding(
                id: "focus.right",
                command: .focus(.right),
                trigger: .chord(outOfRangeSided),
                repeatWhileHeld: true,
                onRelease: true
            )
        ])
        XCTAssertTrue(plan.sideSpecificRegistrations.isEmpty)
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-17

    func testRetargetingHyperChordsPreservesRepeatWhileHeldOnReleaseAndUnknownKeyCode() throws {
        defer { KeySymbolMapper.setHyperKeyModifiers(.default) }

        let threeModifiers = try XCTUnwrap(HyperKeyModifiers.fromHumanReadable("Control+Option+Command"))
        let knownKey = HotkeyBinding(
            id: "focus.left",
            command: .focus(.left),
            trigger: .chord(KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: KeySymbolMapper.hyperModifiers)),
            modeKey: KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: 0),
            repeatWhileHeld: true,
            onRelease: true
        )
        let unknownKey = HotkeyBinding(
            id: "focus.right",
            command: .focus(.right),
            trigger: .chord(KeyBinding(keyCode: 9999, modifiers: KeySymbolMapper.hyperModifiers)),
            repeatWhileHeld: true,
            onRelease: false
        )

        let retargeted = HotkeyBindingRegistry.retargetingHyperChords([knownKey, unknownKey], to: threeModifiers)

        XCTAssertEqual(
            retargeted[0].binding,
            .chord(KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: threeModifiers.carbonMask))
        )
        XCTAssertTrue(retargeted[0].repeatWhileHeld)
        XCTAssertTrue(retargeted[0].onRelease)
        XCTAssertEqual(retargeted[0].modeKey, knownKey.modeKey)

        XCTAssertEqual(
            retargeted[1].binding,
            .chord(KeyBinding(keyCode: 9999, modifiers: threeModifiers.carbonMask))
        )
        XCTAssertTrue(retargeted[1].repeatWhileHeld)
        XCTAssertFalse(retargeted[1].onRelease)
    }

    func testLuauEncodeAndDecodeUseContextWithoutMutatingGlobalHyperModifiers() throws {
        defer { KeySymbolMapper.setHyperKeyModifiers(.default) }

        let liveComposition = try XCTUnwrap(HyperKeyModifiers.fromHumanReadable("Control+Option"))
        let fileComposition = try XCTUnwrap(HyperKeyModifiers.fromHumanReadable("Control+Option+Command"))
        KeySymbolMapper.setHyperKeyModifiers(liveComposition)

        var export = SettingsExport.defaults()
        export.hyperKeyModifiers = fileComposition
        let index = try XCTUnwrap(export.hotkeyBindings.firstIndex { $0.id == "focus.left" })
        export.hotkeyBindings[index].binding = .chord(KeyBinding(
            keyCode: UInt32(kVK_ANSI_H),
            modifiers: fileComposition.carbonMask
        ))

        let encodedFields = try SettingsLuauValue.fields(of: export)
        XCTAssertEqual(KeySymbolMapper.hyperModifiers, liveComposition.carbonMask)

        let decoded = try SettingsLuauDocument.decodeExport(encodedFields)
        XCTAssertEqual(KeySymbolMapper.hyperModifiers, liveComposition.carbonMask)
        XCTAssertEqual(decoded.hyperKeyModifiers, fileComposition)
        let decodedLeft = try XCTUnwrap(decoded.hotkeyBindings.first { $0.id == "focus.left" })
        XCTAssertEqual(
            decodedLeft.binding,
            .chord(KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: fileComposition.carbonMask))
        )
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-16

    func testUnpausingKeyboardModeRetriesPreviouslySystemReservedCarbonHotkey() {
        let center = HotkeyCenter()
        center.carbonRegistrations.syntheticRegistrationCounts = .init()
        let binding = HotkeyBinding(
            id: "focus.left",
            command: .focus(.left),
            trigger: .chord(KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(optionKey)))
        )
        center.updateBindings([binding], systemHyperTrigger: .none)
        center.start()
        defer { center.stop() }

        center.carbonRegistrations.unregister()
        center.registrationFailures[.focus(.left)] = .systemReserved

        XCTAssertTrue(center.performKeyboardModeCommand(.togglePause))
        XCTAssertEqual(center.keyboardModeKind, .paused)

        XCTAssertTrue(center.performKeyboardModeCommand(.togglePause))
        XCTAssertEqual(center.keyboardModeKind, .normal)
        XCTAssertNil(center.registrationFailures[.focus(.left)])
        XCTAssertTrue(center.carbonRegistrations.registeredCommands.contains(.focus(.left)))
    }

    // MARK: - W1-D05-WORLD-STATE-HOTKEYS-18

    func testKeyBindingMasksSidedModifiersToModifiersAndParsesKPPlus() throws {
        let direct = KeyBinding(
            keyCode: UInt32(kVK_ANSI_A),
            modifiers: 0,
            sidedModifiers: SidedModifiers(left: UInt32(cmdKey), right: UInt32(optionKey))
        )
        XCTAssertEqual(direct.sidedModifiers, .none)
        XCTAssertTrue(direct.sidedModifiers.isEmpty)

        let json = Data(#"{"keyCode":0,"modifiers":0,"left":256,"right":2048}"#.utf8)
        let decoded = try JSONDecoder().decode(KeyBinding.self, from: json)
        XCTAssertEqual(decoded.sidedModifiers, .none)
        XCTAssertTrue(decoded.sidedModifiers.isEmpty)

        let kpPlus = try XCTUnwrap(KeySymbolMapper.fromHumanReadable("KP+"))
        XCTAssertEqual(kpPlus, KeyBinding(keyCode: UInt32(kVK_ANSI_KeypadPlus), modifiers: 0))

        let cmdKPPlus = try XCTUnwrap(KeySymbolMapper.fromHumanReadable("Command+KP+"))
        XCTAssertEqual(cmdKPPlus, KeyBinding(keyCode: UInt32(kVK_ANSI_KeypadPlus), modifiers: UInt32(cmdKey)))

        let hyperKPPlus = try XCTUnwrap(KeySymbolMapper.fromHumanReadable("Hyper + KP+"))
        XCTAssertEqual(
            hyperKPPlus,
            KeyBinding(keyCode: UInt32(kVK_ANSI_KeypadPlus), modifiers: KeySymbolMapper.hyperModifiers)
        )

        let cmdMinus = try XCTUnwrap(KeySymbolMapper.fromHumanReadable("Command+-"))
        XCTAssertEqual(cmdMinus, KeyBinding(keyCode: UInt32(kVK_ANSI_Minus), modifiers: UInt32(cmdKey)))

        XCTAssertNil(KeySymbolMapper.fromHumanReadable(""))
        XCTAssertNil(KeySymbolMapper.fromHumanReadable("Command+"))
        XCTAssertNil(KeySymbolMapper.fromHumanReadable("Command+--"))
        XCTAssertNil(KeySymbolMapper.fromHumanReadable("+KP+"))
        XCTAssertNil(KeySymbolMapper.fromHumanReadable("Command++A"))
    }
}
