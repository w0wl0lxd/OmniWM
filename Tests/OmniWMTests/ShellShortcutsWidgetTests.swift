// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import OmniWMScriptHost
import XCTest

@MainActor
final class ShellShortcutsWidgetTests: XCTestCase {
    private func shortcuts(_ hotkeys: [ShellHotkey]) throws -> ShellRenderedWidget {
        let widget = try ShellRenderedWidget("shortcuts")
        widget.set("hotkeys") { writer in
            writer.array(hotkeys.count)
            for hotkey in hotkeys {
                hotkey.write(into: &writer)
            }
        }
        widget.render(ShellBarData())
        return widget
    }

    func testTheBarGlyphOpensThePopout() throws {
        let widget = try shortcuts([])
        XCTAssertTrue(widget.tree().contains { $0.content.action == OMNI_ACTION_POPOUT })
    }

    func testThePopoutGroupsShortcutsByCategoryInSettingsOrder() throws {
        let widget = try shortcuts([
            ShellHotkey(id: "a", name: "Next Workspace", category: "Workspace", keys: "⌥1"),
            ShellHotkey(id: "b", name: "Focus Left", category: "Focus", keys: "⌥H"),
            ShellHotkey(id: "c", name: "Previous Workspace", category: "Workspace", keys: "⌥2")
        ])
        _ = widget.renderPopout()
        let strings = widget.strings(OMNI_VIEW_POPOUT)
        let expected = ["Workspace", "Next Workspace", "⌥1", "Previous Workspace", "⌥2", "Focus", "Focus Left", "⌥H"]
        let positions = expected.map { strings.firstIndex(of: $0) }
        XCTAssertFalse(positions.contains { $0 == nil }, "\(strings)")
        XCTAssertLessThan(
            try XCTUnwrap(strings.firstIndex(of: "Workspace")),
            try XCTUnwrap(strings.firstIndex(of: "Focus"))
        )
        XCTAssertLessThan(
            try XCTUnwrap(strings.firstIndex(of: "Previous Workspace")), try XCTUnwrap(strings.firstIndex(of: "Focus"))
        )
    }

    func testAnEmptyListSaysSo() throws {
        let widget = try shortcuts([])
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains(ShellLocalizer.string("No shortcuts assigned", [])))
    }

    func testTheHotkeysKeyChangesOnlyWhenTheListChanges() {
        var data = ShellWidgetData()
        let before = data
        data.world.hotkeys = [ShellHotkey(id: "a", name: "A", category: "Focus", keys: "⌥A")]
        XCTAssertEqual(data.changedKeys(from: before), ShellDataKey.hotkeys.bit)
        XCTAssertEqual(data.changedKeys(from: data), 0)
    }

    func testTheWorldListsAssignedShortcutsAndFollowsHotkeyChanges() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMShellShortcutsTests")
        var bindings = HotkeyBindingRegistry.defaults()
        let listed = { (binding: HotkeyBinding) in
            !binding.binding.isUnassigned && controller.settings.isCommandFeatureEnabled(binding.command)
        }
        let cleared = try XCTUnwrap(bindings.firstIndex(where: listed))
        let clearedId = bindings[cleared].id
        let kept = try XCTUnwrap(bindings.indices.first { $0 != cleared && listed(bindings[$0]) })
        controller.settings.hotkeyBindings = bindings
        let all = controller.shellHotkeys()
        XCTAssertTrue(all.contains { $0.id == clearedId })
        XCTAssertTrue(all.contains { $0.id == bindings[kept].id })
        XCTAssertTrue(all.allSatisfy { !$0.name.isEmpty && !$0.keys.isEmpty && !$0.category.isEmpty })
        XCTAssertEqual(controller.shellWorld().hotkeys, all)

        bindings[cleared].binding = .unassigned
        controller.settings.hotkeyBindings = bindings
        let after = controller.shellHotkeys()
        XCTAssertFalse(after.contains { $0.id == clearedId })
        XCTAssertEqual(after.count, all.count - 1)
        XCTAssertEqual(controller.shellHotkeys(), after)
    }

    func testTheWorldDropsTheShortcutOfACommandWhoseFeatureIsTurnedOff() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMShellShortcutsTests")
        let bindings = HotkeyBindingRegistry.defaults()
        controller.settings.hotkeyBindings = bindings
        controller.settings.overview.enabled = true
        let overview = try XCTUnwrap(bindings.first {
            $0.command == .presentation(.overview) && !$0.binding.isUnassigned
        })
        XCTAssertTrue(controller.shellHotkeys().contains { $0.id == overview.id })

        controller.settings.overview.enabled = false
        XCTAssertFalse(controller.shellHotkeys().contains { $0.id == overview.id })
        controller.settings.overview.enabled = true
        XCTAssertTrue(controller.shellHotkeys().contains { $0.id == overview.id })
    }
}
