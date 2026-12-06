// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import OmniWMShellCore
import XCTest

@MainActor
final class ShellWorkspacesWidgetOptionTests: XCTestCase {
    private enum Option {
        case flag(Bool)
        case number(Double)
        case text(String)
    }

    private func bar(
        names: [String] = ["Web", "Code", "Chat"], focused: Int = 1, occupied: Set<Int> = [], room: Double? = nil
    ) -> ShellBarData {
        var data = ShellBarData()
        data.workspacesRoom = room
        data.workspaces = names.enumerated().map { index, name in
            let windows = occupied.contains(index) ? [ShellBarItem(
                id: "ow_\(index)", bundle: "com.example.app", name: "App", focused: false, count: 1, hidden: 0,
                windows: [ShellBarWindow(id: "ow_\(index)", title: "Window", focused: false, hidden: false)]
            )] : []
            return ShellBarWorkspace(id: "\(index + 1)", name: name, focused: index == focused, windows: windows)
        }
        return data
    }

    private func make(_ options: [(String, Option)] = [], bar: ShellBarData) throws -> ShellRenderedWidget {
        let widget = try ShellRenderedWidget("workspaces")
        widget.set("settings") { writer in
            writer.map(options.count)
            for (key, option) in options {
                writer.key(key)
                switch option {
                case let .flag(value): writer.bool(value)
                case let .number(value): writer.number(value)
                case let .text(value): writer.string(value)
                }
            }
        }
        widget.render(bar)
        return widget
    }

    private func labels(_ widget: ShellRenderedWidget) -> [String] {
        widget.tree().filter { $0.kind == .label }.map { widget.text.string($0.content.text) }
    }

    private func pill(_ widget: ShellRenderedWidget, _ id: String) throws -> TreeNode {
        try XCTUnwrap(widget.tree().first {
            widget.text.string($0.content.target) == "workspace \(id)" && $0.content.action != 0
        }, "workspace \(id)")
    }

    private func wheel(
        _ widget: ShellRenderedWidget, dy: Double, precise: Bool = false, phase: ShellEvent.Phase? = nil
    ) throws -> [String] {
        let action = try XCTUnwrap(widget.tree().first { $0.content.scrollAction != 0 }?.content.scrollAction)
        var event = ShellEvent(button: .none)
        event.dy = dy
        event.precise = precise
        event.phase = phase
        return widget.invoke(action, event: event)
    }

    func testTheWheelStaysOffUntilTheOptionIsOn() throws {
        let widget = try make(bar: bar())
        XCTAssertFalse(widget.tree().contains { $0.content.scrollAction != 0 })
    }

    func testAWheelNotchSwitchesOneWorkspaceAndStopsAtTheEnds() throws {
        let widget = try make([("scrollSwitch", .flag(true))], bar: bar(focused: 1))
        XCTAssertEqual(try wheel(widget, dy: 1), ["switch-workspace 1"])
        XCTAssertEqual(try wheel(widget, dy: -1), ["switch-workspace 3"])
        let first = try self.make([("scrollSwitch", .flag(true))], bar: bar(focused: 0))
        XCTAssertEqual(try wheel(first, dy: 1), [])
        XCTAssertEqual(try wheel(first, dy: -1), ["switch-workspace 2"])
        let last = try self.make([("scrollSwitch", .flag(true))], bar: bar(focused: 2))
        XCTAssertEqual(try wheel(last, dy: -1), [])
    }

    func testTheWheelWrapsOnlyWhenAsked() throws {
        let options: [(String, Option)] = [("scrollSwitch", .flag(true)), ("scrollWrap", .flag(true))]
        let first = try make(options, bar: bar(focused: 0))
        XCTAssertEqual(try wheel(first, dy: 1), ["switch-workspace 3"])
        let last = try make(options, bar: bar(focused: 2))
        XCTAssertEqual(try wheel(last, dy: -1), ["switch-workspace 1"])
    }

    func testReverseFlipsTheWheelDirection() throws {
        let widget = try make(
            [("scrollSwitch", .flag(true)), ("scrollReverse", .flag(true))], bar: bar(focused: 1)
        )
        XCTAssertEqual(try wheel(widget, dy: 1), ["switch-workspace 3"])
        XCTAssertEqual(try wheel(widget, dy: -1), ["switch-workspace 1"])
    }

    func testATrackpadGestureSwitchesOnceAndTheNextGestureSwitchesAgain() throws {
        let widget = try make([("scrollSwitch", .flag(true))], bar: bar(focused: 1))
        XCTAssertEqual(try wheel(widget, dy: 5, precise: true, phase: .began), [])
        XCTAssertEqual(try wheel(widget, dy: 8, precise: true, phase: .changed), ["switch-workspace 1"])
        XCTAssertEqual(try wheel(widget, dy: 40, precise: true, phase: .changed), [])
        XCTAssertEqual(try wheel(widget, dy: 40, precise: true, phase: .changed), [])
        XCTAssertEqual(try wheel(widget, dy: 0, precise: true, phase: .ended), [])
        XCTAssertEqual(try wheel(widget, dy: -20, precise: true, phase: .began), ["switch-workspace 3"])
    }

    func testAStripThatOverflowsKeepsItsOwnScrolling() throws {
        let options: [(String, Option)] = [("scrollSwitch", .flag(true))]
        let crowded = try make(options, bar: bar(room: 1))
        XCTAssertFalse(crowded.tree().contains { $0.content.scrollAction != 0 })
        let roomy = try make(options, bar: bar(room: 10000))
        XCTAssertTrue(roomy.tree().contains { $0.content.scrollAction != 0 })
    }

    func testRightClickReplacesTheWorkspaceMenuAndMiddleClickRunsItsCommand() throws {
        let plain = try make(bar: bar())
        let menu = try pill(plain, "2")
        XCTAssertTrue(menu.content.menu)
        XCTAssertEqual(menu.content.secondaryAction, 0)
        XCTAssertEqual(plain.text.string(menu.content.action), "switch-workspace 2")

        let custom = try make(
            [("rightClick", .text("switch-workspace next")), ("middleClick", .text("switch-workspace back-and-forth"))],
            bar: bar()
        )
        let node = try pill(custom, "2")
        XCTAssertFalse(node.content.menu)
        XCTAssertEqual(custom.text.string(node.content.secondaryAction), "switch-workspace next")
        XCTAssertEqual(custom.invoke(node.content.action, event: ShellEvent(button: .left)), ["switch-workspace 2"])
        XCTAssertEqual(
            custom.invoke(node.content.action, event: ShellEvent(button: .middle)), ["switch-workspace back-and-forth"]
        )
    }

    func testLabelModeAndCharacterCountShapeTheLabels() throws {
        let names = ["Web", "Code", "Chat"]
        XCTAssertEqual(labels(try make(bar: bar(names: names))), names)
        let short = try make([("characterCount", .number(2))], bar: bar(names: names))
        XCTAssertEqual(labels(short), ["We", "Co", "Ch"])
        let index = try make([("labelMode", .text("index"))], bar: bar(names: names))
        XCTAssertEqual(labels(index), ["1", "2", "3"])
        let none = try make([("labelMode", .text("none"))], bar: bar(names: names))
        XCTAssertEqual(labels(none), [])
    }

    func testLabelsCanShowOnlyOccupiedWorkspaces() throws {
        let names = ["Web", "Code", "Chat"]
        let widget = try make([("showLabelsOnlyWhenOccupied", .flag(true))], bar: bar(names: names, occupied: [0, 2]))
        XCTAssertEqual(labels(widget), ["Web", "Chat"])
        let all = try make(bar: bar(names: names, occupied: [0, 2]))
        XCTAssertEqual(labels(all), names)
    }

    func testFontWeightChangesTheLabelStyle() throws {
        let style = { (weight: String) throws -> UInt32 in
            let widget = try self.make([("fontWeight", .text(weight))], bar: self.bar())
            return try XCTUnwrap(widget.tree().first { $0.kind == .label }).content.style
        }
        XCTAssertNotEqual(try style("regular"), try style("bold"))
        XCTAssertEqual(try style("auto"), try style("auto"))
    }

    func testStateColorsPaintFocusedOccupiedAndEmptyPills() throws {
        let options: [(String, Option)] = [
            ("focusedColor", .text("#FF0000FF")), ("occupiedColor", .text("#00FF00FF")),
            ("emptyColor", .text("#0000FFFF"))
        ]
        let widget = try make(options, bar: bar(focused: 1, occupied: [2]))
        XCTAssertEqual(try pill(widget, "2").paint.fill, Color(packed: 0xFF0000FF))
        XCTAssertEqual(try pill(widget, "3").paint.fill, Color(packed: 0x00FF00FF))
        XCTAssertEqual(try pill(widget, "1").paint.fill, Color(packed: 0x0000FFFF))
        let plain = try self.make(bar: bar(focused: 1, occupied: [2]))
        XCTAssertNotEqual(try pill(plain, "2").paint.fill, Color(packed: 0xFF0000FF))
    }

    func testPillSizeAndIconScaleResizeThePill() throws {
        let height = { (options: [(String, Option)]) throws -> Float in
            try self.pill(self.make(options, bar: self.bar()), "1").layout.height
        }
        let normal = try height([])
        XCTAssertLessThan(try height([("pillSize", .number(0.5))]), normal)
        let scaled = try make([("iconScale", .number(2))], bar: bar(occupied: [0]))
        let icons = try make(bar: bar(occupied: [0]))
        let width = { (widget: ShellRenderedWidget) throws -> Float in
            try XCTUnwrap(widget.tree().first { $0.content.iconRef != 0 }).layout.width
        }
        XCTAssertGreaterThan(try width(scaled), try width(icons))
    }
}
