// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import OmniWMScriptHost
import OmniWMShellCore
import XCTest

// Covers the bundled widget options: clock formats, stats toggles, active-window scrolling, volume clicks
// and brightness on every display.
@MainActor
final class ShellWidgetOptionTests: XCTestCase {
    // 2026-10-07 11:00:00 UTC, far from a day or month boundary in every time zone.
    private static let seconds = 1_791_370_800.0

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

    // MARK: Formatter

    func testTheLiteralPatternKeepsTheFieldOrderOfTheCaller() {
        let english = Locale(identifier: "en_US_POSIX")
        XCTAssertEqual(
            ShellFormatter.literalDate(Self.seconds, pattern: "HH:mm EEE, MMM dd", zone: "UTC", locale: english),
            "11:00 Wed, Oct 07"
        )
        XCTAssertEqual(
            ShellFormatter.literalDate(Self.seconds, pattern: "dd/MM/yyyy", zone: "UTC", locale: english),
            "07/10/2026"
        )
        XCTAssertNil(ShellFormatter.literalDate(Self.seconds, pattern: "", zone: "UTC", locale: english))
        XCTAssertNil(ShellFormatter.literalDate(Self.seconds, pattern: "HH", zone: "Not/AZone", locale: english))
    }

    func testTheLiteralPatternAndTheTemplateDoNotShareACacheEntry() {
        let english = Locale(identifier: "en_US")
        let literal = ShellFormatter.literalDate(Self.seconds, pattern: "yMMMd", zone: "UTC", locale: english)
        let template = ShellFormatter.date(Self.seconds, template: "yMMMd", zone: "UTC", locale: english)
        XCTAssertEqual(literal, "2026Oct7")
        XCTAssertEqual(template, "Oct 7, 2026")
    }

    // MARK: Clock

    private func clock(_ options: [String: ShellServiceValue], vertical: Bool = false) throws -> ShellRenderedWidget {
        let clock = try widget("clock", options)
        clock.set("clock") { $0.string("9:41 AM") }
        clock.set("date") { $0.string("Fri Oct 23") }
        clock.set("seconds") { $0.number(Self.seconds) }
        var bar = ShellBarData()
        bar.style.vertical = vertical
        clock.render(bar)
        return clock
    }

    func testAnEmptyClockFormatKeepsTheDefaultOutput() throws {
        let plain = try clock([:])
        let empty = try clock([
            "formatHorizontal": .text(""), "formatVertical": .text(""), "tooltipFormat": .text("")
        ])
        XCTAssertEqual(empty.strings(), plain.strings())
        XCTAssertTrue(plain.strings().contains("9:41 AM"))
        XCTAssertTrue(plain.strings().contains("Fri Oct 23"))
    }

    func testTheHorizontalClockFormatReplacesTheTimeAndTheDate() throws {
        let custom = try clock(["formatHorizontal": .text("yyyy")])
        let strings = custom.strings()
        XCTAssertTrue(strings.contains("2026"), "\(strings)")
        XCTAssertFalse(strings.contains("9:41 AM"))
        XCTAssertFalse(strings.contains("Fri Oct 23"))
    }

    func testTheVerticalClockFormatWritesOneLabelForEachLine() throws {
        let custom = try clock(["formatVertical": .text("yyyy\nMM")], vertical: true)
        let strings = custom.strings()
        XCTAssertTrue(strings.contains("2026"), "\(strings)")
        XCTAssertTrue(strings.contains("10"), "\(strings)")
        let ignored = try clock(["formatHorizontal": .text("yyyy")], vertical: true)
        XCTAssertFalse(ignored.strings().contains("2026"))
    }

    func testTheClockTooltipUsesItsOwnFormat() throws {
        let custom = try clock(["tooltipFormat": .text("yyyy")])
        XCTAssertTrue(custom.strings().contains("2026"))
        XCTAssertFalse(try clock([:]).strings().contains("2026"))
    }

    // MARK: Stats

    private func stats(_ options: [String: ShellServiceValue]) throws -> ShellRenderedWidget {
        let stats = try widget("stats", options)
        stats.set("cpu") { $0.number(38) }
        stats.set("memory") { $0.number(64) }
        stats.set("disk") { $0.number(34) }
        stats.set("thermal") { ShellThermal(cpu: 71, gpu: 48, gpuName: "GPU").write(into: &$0) }
        stats.set("network") {
            ShellServiceValue.object(["down": .number(1_840_000), "up": .number(312_000)]).write(to: &$0)
        }
        stats.render(ShellBarData())
        return stats
    }

    private func percentages(_ widget: ShellRenderedWidget) -> [String] {
        widget.strings().filter { $0.contains("%") }
    }

    func testTheStatsWidgetShowsOnlyProcessorAndMemoryByDefault() throws {
        let stats = try stats([:])
        XCTAssertEqual(percentages(stats).count, 2)
        XCTAssertTrue(percentages(stats).contains { $0.contains("38") })
        XCTAssertTrue(percentages(stats).contains { $0.contains("64") })
        XCTAssertFalse(stats.strings().contains { $0.contains("°") || $0.contains("↓") })
    }

    func testEachStatsOptionAddsOrRemovesItsOwnMeter() throws {
        let noCpu = try stats(["showCpu": .bool(false)])
        XCTAssertEqual(percentages(noCpu).count, 1)
        XCTAssertFalse(percentages(noCpu).contains { $0.contains("38") })
        let noMemory = try stats(["showMemory": .bool(false)])
        XCTAssertFalse(percentages(noMemory).contains { $0.contains("64") })
        let disk = try stats(["showDisk": .bool(true)])
        XCTAssertTrue(percentages(disk).contains { $0.contains("34") })
        let cpuTemp = try stats(["showCpuTemp": .bool(true)])
        XCTAssertTrue(cpuTemp.strings().contains("71°"))
        XCTAssertFalse(cpuTemp.strings().contains("48°"))
        let gpuTemp = try stats(["showGpuTemp": .bool(true)])
        XCTAssertTrue(gpuTemp.strings().contains("48°"))
        XCTAssertFalse(gpuTemp.strings().contains("71°"))
        let network = try stats(["showNetwork": .bool(true)])
        XCTAssertTrue(network.strings().contains { $0.contains("↓") && $0.contains("↑") })
    }

    func testAMissingTemperatureHidesItsMeter() throws {
        let stats = try widget("stats", ["showCpuTemp": .bool(true), "showGpuTemp": .bool(true)])
        stats.set("cpu") { $0.number(38) }
        stats.set("memory") { $0.number(64) }
        stats.set("thermal") { ShellThermal(cpu: nil, gpu: nil, gpuName: nil).write(into: &$0) }
        stats.render(ShellBarData())
        XCTAssertFalse(stats.strings().contains { $0.contains("°") })
    }

    func testCompactStatsDropTheProgressBars() throws {
        XCTAssertTrue(try stats([:]).tree().contains { $0.kind == .progress })
        XCTAssertFalse(try stats(["compact": .bool(true)]).tree().contains { $0.kind == .progress })
    }

    // MARK: Active window

    private func activeWindow(_ scrolling: String?) throws -> ShellRenderedWidget {
        let window = try widget("active-window", scrolling.map { ["scrolling": .text($0)] } ?? [:])
        window.set("app") { $0.string("Finder") }
        window.set("bundle") { $0.string("com.apple.finder") }
        window.set("title") { $0.string("A very long document title") }
        window.render(ShellBarData())
        return window
    }

    private func marquee(_ widget: ShellRenderedWidget) -> [Bool] {
        widget.tree().filter { $0.content.marquee }.map { _ in true }
    }

    func testTheActiveWindowTitleScrollsAlwaysByDefault() throws {
        XCTAssertEqual(marquee(try activeWindow(nil)).count, 1)
        XCTAssertEqual(marquee(try activeWindow("always")).count, 1)
        XCTAssertFalse(try activeWindow(nil).tree().contains { $0.content.hoverAction != 0 })
    }

    func testTheActiveWindowTitleStaysStillWhenScrollingIsNever() throws {
        let window = try activeWindow("never")
        XCTAssertEqual(marquee(window), [])
        XCTAssertTrue(window.strings().contains("A very long document title"))
    }

    func testTheActiveWindowTitleScrollsOnlyWhileThePointerIsOverIt() throws {
        let window = try activeWindow("hover")
        XCTAssertEqual(marquee(window), [])
        let hover = try XCTUnwrap(window.tree().first { $0.content.hoverAction != 0 }?.content.hoverAction)
        var event = ShellEvent(button: .none)
        event.kind = .hover
        event.phase = .began
        window.invoke(hover, event: event)
        window.render(ShellBarData())
        XCTAssertEqual(marquee(window).count, 1)
        event.phase = .ended
        window.invoke(hover, event: event)
        window.render(ShellBarData())
        XCTAssertEqual(marquee(window), [])
    }

    // MARK: Volume

    private func volume(_ options: [String: ShellServiceValue]) throws -> ShellRenderedWidget {
        let volume = try widget("volume", options)
        volume.set("volume") { $0.number(40) }
        volume.render(ShellBarData())
        return volume
    }

    func testTheVolumeWidgetKeepsItsClicksByDefault() throws {
        let volume = try volume([:])
        let node = try XCTUnwrap(volume.tree().first { $0.content.action != 0 })
        XCTAssertEqual(node.content.action, OMNI_ACTION_POPOUT)
        XCTAssertEqual(node.content.secondaryAction, 0)
    }

    func testTheVolumeMiddleClickRunsTheConfiguredCommand() throws {
        let volume = try volume(["middleClick": .text("mute")])
        let node = try XCTUnwrap(volume.tree().first { $0.content.action != 0 })
        let action = node.content.action
        XCTAssertEqual(volume.invoke(action, event: button(.middle)), ["volume mute"])
        XCTAssertEqual(volume.invoke(action, event: button(.left)), [])
    }

    func testTheVolumeRightClickAcceptsShortcutsAndCommands() throws {
        let settings = try volume(["rightClick": .text("settings")])
        let node = try XCTUnwrap(settings.tree().first { $0.content.secondaryAction != 0 })
        XCTAssertEqual(settings.text.string(node.content.secondaryAction), "sound settings")
        let mute = try volume(["rightClick": .text("mute")])
        let muted = try XCTUnwrap(mute.tree().first { $0.content.secondaryAction != 0 })
        XCTAssertEqual(mute.text.string(muted.content.secondaryAction), "volume mute")
        let custom = try volume(["rightClick": .text("volume set 30")])
        let command = try XCTUnwrap(custom.tree().first { $0.content.secondaryAction != 0 })
        XCTAssertEqual(custom.text.string(command.content.secondaryAction), "volume set 30")
    }

    func testTheSoundSettingsCommandOpensTheSoundPane() {
        XCTAssertEqual(ShellAction("sound settings"), .settings(.sound))
        XCTAssertEqual(
            ShellSettingsPane.sound.url?.absoluteString, "x-apple.systempreferences:com.apple.Sound-Settings.extension"
        )
    }

    // MARK: Brightness

    private func brightness(
        _ options: [String: ShellServiceValue], displays: [ShellBrightness.Display]
    ) throws -> ShellRenderedWidget {
        let widget = try widget("brightness", options)
        widget.set("brightness") {
            ShellBrightness(
                value: displays.first?.value ?? 50, available: true, mainDisplayId: displays.first?.id,
                displays: displays
            ).write(into: &$0)
        }
        widget.render(ShellBarData())
        return widget
    }

    private func scroll(_ widget: ShellRenderedWidget, dy: Double) throws -> [String] {
        let action = try XCTUnwrap(widget.tree().first { $0.content.scrollAction != 0 }?.content.scrollAction)
        var event = ShellEvent(button: .none)
        event.dy = dy
        return widget.invoke(action, event: event)
    }

    func testBrightnessScrollMovesEveryAvailableDisplayWhenAsked() throws {
        let displays = [
            ShellBrightness.Display(id: "AAAA", name: "Built-in", value: 50, available: true),
            ShellBrightness.Display(id: "BBBB", name: "Studio", value: 25, available: true),
            ShellBrightness.Display(id: "CCCC", name: "Locked", value: 80, available: false)
        ]
        let all = try brightness(["applyToAllMonitors": .bool(true)], displays: displays)
        XCTAssertEqual(
            try scroll(all, dy: 1), ["brightness display AAAA set 56", "brightness display BBBB set 31"]
        )
        XCTAssertEqual(
            try scroll(all, dy: -2), ["brightness display AAAA set 44", "brightness display BBBB set 19"]
        )
        // The host has not republished, so the second scroll continues from the first write.
        let single = try brightness([:], displays: displays)
        XCTAssertEqual(try scroll(single, dy: 1), ["brightness up"])
    }

    func testBrightnessScrollOnEveryDisplayStaysInRange() throws {
        let displays = [
            ShellBrightness.Display(id: "AAAA", name: "Built-in", value: 98, available: true),
            ShellBrightness.Display(id: "BBBB", name: "Studio", value: 3, available: true)
        ]
        let all = try brightness(["applyToAllMonitors": .bool(true)], displays: displays)
        XCTAssertEqual(try scroll(all, dy: 1), ["brightness display AAAA set 100", "brightness display BBBB set 9"])
        XCTAssertEqual(try scroll(all, dy: -1), ["brightness display AAAA set 94", "brightness display BBBB set 3"])
    }
}
