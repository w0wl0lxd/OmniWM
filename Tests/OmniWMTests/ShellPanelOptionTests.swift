// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import OmniWMScriptHost
import OmniWMShellCore
import XCTest

// Covers the workspace icon options, the Night Shift slider and the shortcuts filter.
@MainActor
final class ShellPanelOptionTests: XCTestCase {
    private func widget(_ name: String, _ options: [String: ShellServiceValue] = [:]) throws -> ShellRenderedWidget {
        let widget = try ShellRenderedWidget(name)
        widget.set("settings") { ShellServiceValue.object(options).write(to: &$0) }
        return widget
    }

    private func button(
        _ button: ShellEvent.Button, phase: ShellEvent.Phase? = nil, value: Double? = nil
    ) -> ShellEvent {
        var event = ShellEvent(button: button)
        event.phase = phase
        event.value = value
        return event
    }

    // MARK: Workspaces

    private func workspaces(_ options: [String: ShellServiceValue]) throws -> ShellRenderedWidget {
        let widget = try widget("workspaces", options)
        let item = { (id: String, focused: Bool) in
            ShellBarItem(
                id: id, bundle: "com.apple.finder", name: "Finder", focused: focused, count: 1, hidden: 0,
                windows: [ShellBarWindow(id: id, title: id, focused: focused, hidden: false)]
            )
        }
        var bar = ShellBarData(island: .all, badges: "text")
        bar.workspaces = [
            ShellBarWorkspace(id: "1", name: "1", focused: true, windows: [item("ow_a", true)]),
            ShellBarWorkspace(id: "2", name: "2", focused: false, windows: [item("ow_b", false)])
        ]
        widget.render(bar)
        return widget
    }

    private func icon(_ widget: ShellRenderedWidget, _ id: String) throws -> TreeNode {
        try XCTUnwrap(widget.tree().first {
            $0.content.iconSource == .window && widget.text.string($0.content.iconRef) == id
        })
    }

    func testWorkspaceIconsKeepTheBarOpacityByDefault() throws {
        let widget = try workspaces([:])
        XCTAssertEqual(try icon(widget, "ow_a").paint.opacity, 1)
        XCTAssertEqual(try icon(widget, "ow_b").paint.opacity, 0.5)
    }

    func testTheWidgetInactiveOpacityOverridesTheBarValue() throws {
        let widget = try workspaces(["inactiveOpacity": .number(0.8)])
        XCTAssertEqual(try icon(widget, "ow_a").paint.opacity, 1)
        XCTAssertEqual(try icon(widget, "ow_b").paint.opacity, 0.8, accuracy: 0.001)
        let opaque = try workspaces(["inactiveOpacity": .number(1)])
        XCTAssertEqual(try icon(opaque, "ow_b").paint.opacity, 1)
    }

    func testColorizedIconsTakeTheWorkspaceColor() throws {
        let plain = try workspaces([:])
        let tinted = try workspaces(["colorizeIcons": .bool(true)])
        XCTAssertNotEqual(try icon(tinted, "ow_a").content.color, try icon(plain, "ow_a").content.color)
        XCTAssertNotEqual(try icon(tinted, "ow_b").content.color, try icon(plain, "ow_b").content.color)
        let off = try workspaces(["colorizeIcons": .bool(false)])
        XCTAssertEqual(try icon(off, "ow_a").content.color, try icon(plain, "ow_a").content.color)
    }

    // MARK: Night Shift

    private func nightShift(
        _ status: ShellNightShift, _ options: [String: ShellServiceValue] = [:]
    ) throws -> ShellRenderedWidget {
        let widget = try widget("night-shift", options)
        widget.set("nightShift") { status.write(into: &$0) }
        widget.render(ShellBarData())
        return widget
    }

    func testTheNightShiftClickStillTogglesByDefault() throws {
        let widget = try nightShift(ShellNightShift(available: true, enabled: true, strength: 40))
        let node = try XCTUnwrap(widget.tree().first { $0.content.action != 0 })
        XCTAssertEqual(widget.text.string(node.content.action), "night-shift off")
    }

    func testTheWarmthOptionOpensThePopoutOnlyWhenMacOSReportsWarmth() throws {
        let options = ["warmthSlider": ShellServiceValue.bool(true)]
        let warm = try nightShift(ShellNightShift(available: true, enabled: true, strength: 40), options)
        XCTAssertEqual(try XCTUnwrap(warm.tree().first { $0.content.action != 0 }).content.action, OMNI_ACTION_POPOUT)
        let plain = try nightShift(ShellNightShift(available: true, enabled: false), options)
        let node = try XCTUnwrap(plain.tree().first { $0.content.action != 0 })
        XCTAssertEqual(plain.text.string(node.content.action), "night-shift on")
    }

    func testTheWarmthSliderSendsThePercentWhenTheDragEnds() throws {
        let widget = try nightShift(
            ShellNightShift(available: true, enabled: true, strength: 40), ["warmthSlider": .bool(true)]
        )
        let nodes = widget.renderPopout()
        let slider = try XCTUnwrap(nodes.first { $0.kind == .slider })
        XCTAssertEqual(slider.content.value, 400)
        XCTAssertEqual(
            widget.invoke(slider.content.action, view: OMNI_VIEW_POPOUT, event: button(
                .left,
                phase: .changed,
                value: 0.5
            )),
            []
        )
        XCTAssertEqual(
            widget.invoke(
                slider.content.action,
                view: OMNI_VIEW_POPOUT,
                event: button(.left, phase: .ended, value: 0.504)
            ),
            ["night-shift strength 50"]
        )
        XCTAssertEqual(
            widget.invoke(
                slider.content.action,
                view: OMNI_VIEW_POPOUT,
                event: button(.left, phase: .cancelled, value: 0.9)
            ),
            []
        )
    }

    func testThePopoutHidesTheSliderWithoutAWarmthValue() throws {
        let widget = try nightShift(ShellNightShift(available: true, enabled: true))
        XCTAssertFalse(widget.renderPopout().contains { $0.kind == .slider })
    }

    func testTheControlCenterDisplaysTabShowsTheWarmthSlider() throws {
        let center = try widget("control-center", ["tab": .text("displays")])
        center.set("nightShift") { ShellNightShift(available: true, enabled: true, strength: 70).write(into: &$0) }
        let slider = try XCTUnwrap(center.renderPopout().first {
            $0.kind == .slider && center.text.string($0.content.help) == ShellLocalizer.string("Warmth", [])
        })
        XCTAssertEqual(slider.content.value, 700)
        center.set("nightShift") { ShellNightShift(available: true, enabled: true).write(into: &$0) }
        XCTAssertFalse(center.renderPopout().contains {
            $0.kind == .slider && center.text.string($0.content.help) == ShellLocalizer.string("Warmth", [])
        })
    }

    func testNightShiftStrengthCommandsAcceptOnlyAPercentage() {
        XCTAssertEqual(ShellAction("night-shift strength 0"), .nightShift(.strength(0)))
        XCTAssertEqual(ShellAction("night-shift strength 62.5"), .nightShift(.strength(62.5)))
        for command in [
            "night-shift strength", "night-shift strength 101", "night-shift strength -1", "night-shift strength nan",
            "night-shift strength inf", "night-shift strength 10 20", "night-shift strength abc"
        ] {
            XCTAssertNil(ShellAction(command), command)
        }
    }

    // MARK: Shortcuts

    private let hotkeys = [
        ShellHotkey(id: "a", name: "Next Workspace", category: "Workspace", keys: "⌥1"),
        ShellHotkey(id: "b", name: "Focus Left", category: "Focus", keys: "⌥H"),
        ShellHotkey(id: "c", name: "Previous Workspace", category: "Workspace", keys: "⌥2")
    ]

    private func shortcuts(_ list: [ShellHotkey], query: String? = nil) throws -> ShellRenderedWidget {
        let widget = try ShellRenderedWidget("shortcuts")
        widget.set("hotkeys") { writer in
            writer.array(list.count)
            for hotkey in list {
                hotkey.write(into: &writer)
            }
        }
        widget.render(ShellBarData())
        _ = widget.renderPopout()
        if let query {
            try filter(widget, query)
        }
        return widget
    }

    private func filter(_ widget: ShellRenderedWidget, _ query: String) throws {
        let input = try XCTUnwrap(widget.renderPopout().first { $0.kind == .input })
        widget.invoke(input.content.action, view: OMNI_VIEW_POPOUT, event: textEvent(query))
        _ = widget.renderPopout()
    }

    private func textEvent(_ text: String) -> ShellEvent {
        var event = ShellEvent(button: .none)
        event.kind = .textChange
        event.text = text
        return event
    }

    func testTheShortcutsPopoutListsEverythingWithoutAQuery() throws {
        let widget = try shortcuts(hotkeys)
        let strings = widget.strings(OMNI_VIEW_POPOUT)
        for name in ["Next Workspace", "Focus Left", "Previous Workspace"] {
            XCTAssertTrue(strings.contains(name), "\(strings)")
        }
        XCTAssertTrue(widget.renderPopout().contains { $0.kind == .input })
    }

    func testTheShortcutsFilterMatchesNameCategoryAndKeysWithoutCase() throws {
        let byName = try shortcuts(hotkeys, query: "FOCUS")
        XCTAssertEqual(byName.strings(OMNI_VIEW_POPOUT).filter { hotkeys.map(\.name).contains($0) }, ["Focus Left"])
        let byCategory = try shortcuts(hotkeys, query: "workspace")
        let categoryNames = byCategory.strings(OMNI_VIEW_POPOUT).filter { hotkeys.map(\.name).contains($0) }
        XCTAssertEqual(categoryNames, ["Next Workspace", "Previous Workspace"])
        let byKeys = try shortcuts(hotkeys, query: "⌥h")
        XCTAssertEqual(byKeys.strings(OMNI_VIEW_POPOUT).filter { hotkeys.map(\.name).contains($0) }, ["Focus Left"])
        let words = try shortcuts(hotkeys, query: "prev work")
        XCTAssertEqual(
            words.strings(OMNI_VIEW_POPOUT).filter { hotkeys.map(\.name).contains($0) },
            ["Previous Workspace"]
        )
    }

    func testTheShortcutsFilterTreatsPatternCharactersAsText() throws {
        let widget = try shortcuts(hotkeys, query: "%")
        let strings = widget.strings(OMNI_VIEW_POPOUT)
        XCTAssertTrue(strings.contains(ShellLocalizer.string("No matching shortcuts", [])))
        XCTAssertFalse(strings.contains("Focus Left"))
    }

    func testTheShortcutsPopoutHasABindableToggleAction() throws {
        let spec = try XCTUnwrap(ActionCatalog.shellToggleSpec(name: "shortcuts"))
        XCTAssertEqual(spec.id, "toggleShellWidget.shortcuts")
        XCTAssertEqual(spec.command, .shellToggle("shortcuts"))
    }

    func testAnEmptyShortcutListHasNoFilterField() throws {
        let widget = try shortcuts([])
        XCTAssertFalse(widget.renderPopout().contains { $0.kind == .input })
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains(ShellLocalizer.string("No shortcuts assigned", [])))
    }
}
