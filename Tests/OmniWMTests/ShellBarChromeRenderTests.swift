// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import OmniWMScriptHost
import OmniWMShellCore
import XCTest

@MainActor
final class ShellBarChromeRenderTests: XCTestCase {
    private static let host = "battery"

    private let strip = """
    local look = require("../lib/look")
    function render(ctx)
        return look.bar(ctx, { onClick = "left-command", ui.text{ text = "x" } })
    end
    """

    func testDefaultStyleLeavesTheCapsuleLookUnchanged() throws {
        let widget = try render(strip, style: ShellBarStyle())
        let root = try XCTUnwrap(widget.tree().first)
        let base = try Self.base()
        XCTAssertEqual(root.layout.gap, Float(5 * (ShellBarStyle().height / base)), accuracy: 0.001)
        XCTAssertEqual(root.paint.strokeWidth, 0)
        XCTAssertEqual(root.content.secondaryAction, 0)
        XCTAssertEqual(widget.text.string(root.content.action), "left-command")
    }

    func testWidgetSpacingSetsTheGapInsideTheWidget() throws {
        var style = ShellBarStyle()
        style.spacing = 9
        let root = try XCTUnwrap(render(strip, style: style).tree().first)
        XCTAssertEqual(root.layout.gap, 9)

        style.spacing = 0
        XCTAssertEqual(try XCTUnwrap(render(strip, style: style).tree().first).layout.gap, 0)
    }

    func testCornerRadiusAppliesAndStopsAtHalfTheCrossSize() throws {
        var style = ShellBarStyle()
        style.radius = 3
        XCTAssertEqual(try XCTUnwrap(render(strip, style: style).tree().first).paint.cornerRadius, 3)

        style.radius = 500
        let cross = Float(style.height - 4)
        XCTAssertEqual(try XCTUnwrap(render(strip, style: style).tree().first).paint.cornerRadius, cross / 2)
    }

    func testOutlineDrawsABorderUnlessTheWidgetBringsItsOwn() throws {
        var style = ShellBarStyle()
        style.outline = 2
        let plain = try XCTUnwrap(render(strip, style: style).tree().first)
        XCTAssertEqual(plain.paint.strokeWidth, 2)

        let own = """
        local look = require("../lib/look")
        function render(ctx)
            return look.bar(ctx, { border = "accent", ui.text{ text = "x" } })
        end
        """
        let owned = try XCTUnwrap(render(own, style: style).tree().first)
        XCTAssertEqual(owned.paint.strokeWidth, 2)
        XCTAssertNotEqual(owned.paint.stroke, plain.paint.stroke)
    }

    func testFontScaleScalesTheBarScale() throws {
        let probe = """
        local look = require("../lib/look")
        function render(ctx)
            return ui.text{ text = tostring(look.scale(ctx)) }
        end
        """
        var style = ShellBarStyle()
        style.height = try Self.base()
        XCTAssertEqual(try number(probe, style: style), 1, accuracy: 0.0001)
        style.fontScale = 1.5
        XCTAssertEqual(try number(probe, style: style), 1.5, accuracy: 0.0001)
    }

    func testRightClickCommandFillsInOnlyWhenTheWidgetHasNone() throws {
        var style = ShellBarStyle()
        style.rightClick = "control-center toggle"
        let widget = try render(strip, style: style)
        let root = try XCTUnwrap(widget.tree().first)
        XCTAssertEqual(widget.text.string(root.content.secondaryAction), "control-center toggle")

        let own = """
        local look = require("../lib/look")
        function render(ctx)
            return look.bar(ctx, { onRightClick = "own-command", ui.text{ text = "x" } })
        end
        """
        let owned = try render(own, style: style)
        let ownRoot = try XCTUnwrap(owned.tree().first)
        XCTAssertEqual(owned.text.string(ownRoot.content.secondaryAction), "own-command")
    }

    func testMiddleClickCommandRunsOnMiddleAndKeepsTheLeftClick() throws {
        var style = ShellBarStyle()
        style.middleClick = "toggle-bar"
        let widget = try render(strip, style: style)
        let action = try XCTUnwrap(widget.tree().first).content.action
        XCTAssertNotEqual(action, 0)
        XCTAssertEqual(widget.invoke(action, event: ShellEvent(button: .middle)), ["toggle-bar"])
        XCTAssertEqual(widget.invoke(action, event: ShellEvent(button: .left)), ["left-command"])
    }

    func testMiddleClickCommandWorksOnAWidgetWithoutAClickAndCallsAFunctionClick() throws {
        var style = ShellBarStyle()
        style.middleClick = "toggle-bar"
        let bare = """
        local look = require("../lib/look")
        function render(ctx)
            return look.bar(ctx, { ui.text{ text = "x" } })
        end
        """
        let plain = try render(bare, style: style)
        let plainAction = try XCTUnwrap(plain.tree().first).content.action
        XCTAssertEqual(plain.invoke(plainAction, event: ShellEvent(button: .middle)), ["toggle-bar"])
        XCTAssertEqual(plain.invoke(plainAction, event: ShellEvent(button: .left)), [])

        let handler = """
        local look = require("../lib/look")
        function render(ctx)
            return look.bar(ctx, {
                onClick = function(ctx, event) omniwm.run("handler " .. event.button) end,
                ui.text{ text = "x" }
            })
        end
        """
        let custom = try render(handler, style: style)
        let customAction = try XCTUnwrap(custom.tree().first).content.action
        XCTAssertEqual(custom.invoke(customAction, event: ShellEvent(button: .left)), ["handler left"])
        XCTAssertEqual(custom.invoke(customAction, event: ShellEvent(button: .middle)), ["toggle-bar"])
    }

    func testMiddleClickCommandLeavesAPopoutClickNative() throws {
        var style = ShellBarStyle()
        style.middleClick = "toggle-bar"
        let popout = """
        local look = require("../lib/look")
        function render(ctx)
            return look.bar(ctx, { onClick = ui.popout, ui.text{ text = "x" } })
        end
        """
        let widget = try render(popout, style: style)
        let root = try XCTUnwrap(widget.tree().first)
        XCTAssertEqual(root.content.action, UInt32(OMNI_ACTION_POPOUT))
        XCTAssertTrue(root.content.opensPopout || root.content.action == UInt32(OMNI_ACTION_POPOUT))
    }

    func testACommandClickMakesAPassiveWidgetHoverable() throws {
        let bare = """
        local look = require("../lib/look")
        function render(ctx)
            return look.bar(ctx, { ui.text{ text = "x" } })
        end
        """
        let passive = try XCTUnwrap(render(bare, style: ShellBarStyle()).tree().first).content.hover
        var style = ShellBarStyle()
        style.middleClick = "toggle-bar"
        let clickable = try XCTUnwrap(render(bare, style: style).tree().first).content.hover
        XCTAssertNotEqual(passive, clickable)
    }

    func testBehaviourOverwriteKeepsTheMiddleClickCommand() throws {
        var style = ShellBarStyle()
        style.middleClick = "toggle-bar"
        let overwrite = """
        local look = require("../lib/look")
        function render(ctx)
            local behaviour = { onClick = "left-command" }
            local props = table.clone(behaviour)
            props[1] = ui.text{ text = "x" }
            local button = look.bar(ctx, props)
            look.behave(ctx, button, behaviour)
            return button
        end
        """
        let widget = try render(overwrite, style: style)
        let action = try XCTUnwrap(widget.tree().first).content.action
        XCTAssertEqual(widget.invoke(action, event: ShellEvent(button: .middle)), ["toggle-bar"])
        XCTAssertEqual(widget.invoke(action, event: ShellEvent(button: .left)), ["left-command"])
    }

    func testWidgetSpacingOverridesAGapTheWidgetSetsItself() throws {
        var style = ShellBarStyle()
        style.spacing = 2
        let own = """
        local look = require("../lib/look")
        function render(ctx)
            return look.bar(ctx, { gap = 11, ui.text{ text = "x" } })
        end
        """
        XCTAssertEqual(try XCTUnwrap(render(own, style: style).tree().first).layout.gap, 2)
        style.spacing = -1
        XCTAssertEqual(try XCTUnwrap(render(own, style: style).tree().first).layout.gap, 11)
    }

    private func render(_ source: String, style: ShellBarStyle) throws -> ShellRenderedWidget {
        let widget = try ShellRenderedWidget.probe(source, modulesOf: Self.host)
        var bar = ShellBarData()
        bar.style = style
        widget.render(bar)
        return widget
    }

    private func number(_ source: String, style: ShellBarStyle) throws -> Double {
        let widget = try render(source, style: style)
        return try XCTUnwrap(widget.strings().first.flatMap(Double.init))
    }

    private static func base() throws -> Double {
        try ShellRenderedWidget.bundledNumber("module.base", requiring: "look", from: host)
    }
}
