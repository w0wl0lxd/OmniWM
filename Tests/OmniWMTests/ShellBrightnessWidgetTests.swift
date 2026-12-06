// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import OmniWMScriptHost
import OmniWMShellCore
import XCTest

@MainActor
final class ShellBrightnessWidgetTests: XCTestCase {
    private func display(_ name: String, value: Double = 50, available: Bool = true) -> ShellBrightness.Display {
        ShellBrightness.Display(id: UUID().uuidString, name: name, value: value, available: available)
    }

    private func brightness(
        _ displays: [ShellBrightness.Display] = [], value: Double = 50, available: Bool = true, showPercent: Bool = true
    ) throws -> ShellRenderedWidget {
        let widget = try ShellRenderedWidget("brightness")
        widget.set("settings") { ShellServiceValue.object(["showPercent": .bool(showPercent)]).write(to: &$0) }
        widget.set("brightness") {
            ShellBrightness(
                value: value, available: available, mainDisplayId: displays.first?.id, displays: displays
            ).write(into: &$0)
        }
        widget.render(ShellBarData())
        return widget
    }

    private func scroll(_ widget: ShellRenderedWidget, dy: Double, precise: Bool = false) throws -> [String] {
        let action = try XCTUnwrap(widget.tree().first { $0.content.scrollAction != 0 }?.content.scrollAction)
        var event = ShellEvent(button: .none)
        event.dy = dy
        event.precise = precise
        return widget.invoke(action, event: event)
    }

    func testTheBarWidgetStaysEmptyWithoutBrightnessControl() throws {
        let widget = try brightness(available: false)
        XCTAssertEqual(widget.strings(), [])
        XCTAssertFalse(widget.tree().contains { $0.content.scrollAction != 0 })
    }

    func testTheBarWidgetShowsThePercentageAndOpensItsPopout() throws {
        let widget = try brightness([display("Built-in")])
        XCTAssertTrue(widget.strings().contains { $0.contains("50") })
        XCTAssertTrue(widget.tree().contains { $0.content.action == OMNI_ACTION_POPOUT })
        let quiet = try brightness([display("Built-in")], showPercent: false)
        XCTAssertFalse(quiet.strings().contains { $0.contains("50") })
    }

    func testAWheelNotchMovesBrightnessOneStep() throws {
        let widget = try brightness([display("Built-in")])
        XCTAssertEqual(try scroll(widget, dy: 1), ["brightness up"])
        XCTAssertEqual(try scroll(widget, dy: -1), ["brightness down"])
    }

    func testATrackpadSwipeNeedsTwelvePointsPerStep() throws {
        let widget = try brightness([display("Built-in")])
        XCTAssertEqual(try scroll(widget, dy: 6, precise: true), [])
        XCTAssertEqual(try scroll(widget, dy: 6, precise: true), ["brightness up"])
        XCTAssertEqual(try scroll(widget, dy: -30, precise: true), ["brightness down", "brightness down"])
    }

    func testThePopoutListsOneSliderForEachDisplay() throws {
        let displays = [
            display("Built-in", value: 60),
            display("Studio", value: 25),
            display("Locked", available: false)
        ]
        let widget = try brightness(displays)
        let sliders = widget.renderPopout().filter { $0.kind == .slider }
        XCTAssertEqual(sliders.map { widget.text.string($0.content.help) }, ["Built-in", "Studio"])
        XCTAssertEqual(sliders.map(\.content.value), [600, 250])
        let strings = widget.strings(OMNI_VIEW_POPOUT)
        XCTAssertTrue(strings.contains("Locked"))
        XCTAssertTrue(strings.contains(ShellLocalizer.string("Unavailable", [])))
    }

    func testTheMainDisplayRowAppearsWhenOnlyTheMainValueIsKnown() throws {
        let widget = try brightness([], value: 40)
        XCTAssertEqual(widget.renderPopout().filter { $0.kind == .slider }.count, 1)
    }

    func testNightShiftStaysEmptyUntilTheDisplayCanUseIt() throws {
        let widget = try ShellRenderedWidget("night-shift")
        widget.render(ShellBarData())
        XCTAssertTrue(widget.tree().allSatisfy { $0.content.action == 0 })
        widget.set("nightShift") { ShellNightShift().write(into: &$0) }
        widget.render(ShellBarData())
        XCTAssertTrue(widget.tree().allSatisfy { $0.content.action == 0 })
    }

    func testNightShiftClickTogglesAndRightClickOpensDisplaySettings() throws {
        for (enabled, command) in [(false, "night-shift on"), (true, "night-shift off")] {
            let widget = try ShellRenderedWidget("night-shift")
            widget.set("nightShift") { ShellNightShift(available: true, enabled: enabled).write(into: &$0) }
            widget.render(ShellBarData())
            let node = try XCTUnwrap(widget.tree().first { $0.content.action != 0 })
            XCTAssertEqual(widget.text.string(node.content.action), command)
            XCTAssertEqual(widget.text.string(node.content.secondaryAction), "brightness settings")
        }
    }
}
