// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import TOML
import XCTest

@MainActor
final class ShellDisplayLaneTests: XCTestCase {
    private let main = Monitor.ID(displayId: 92_401)
    private let side = Monitor.ID(displayId: 92_402)

    private func makeHost(bars: [ShellBarKey: ShellBarData], names: [String]) -> ShellWidgetHost {
        let host = ShellWidgetHost(
            configDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            resources: ShellResources(motion: MotionPolicy(animationsEnabled: false)),
            world: { ShellWorldData() }, vars: { [:] }, bars: { [:] },
            onLayoutChange: {}, onCommand: { _, _ in }, onMenu: { _ in },
            onPreview: { _ in }, onDrag: { _ in }, onPopoutChange: {}, onTitleDemandChange: { _ in }
        )
        host.config.leading = ["workspaces", "volume"]
        host.config.trailing = ["clock"]
        host.config.priority = ["clock"]
        host.bars = bars
        for name in names {
            let state = ShellWidgetHost.WidgetState(
                name: name, sourceURL: URL(fileURLWithPath: "/tmp/\(name)/init.luau")
            )
            host.widgets[name] = state
            host.place(state)
            for key in state.instances.keys {
                state.instances[key]?.size = CGSize(width: 20, height: 10)
            }
        }
        host.refreshSlots()
        return host
    }

    func testTwoDisplaysKeepTheirOwnLanesAndPriorities() {
        let sideLanes = ShellBarLanes(leading: ["clock"], center: ["volume"], trailing: [], priority: ["volume"])
        let host = makeHost(
            bars: [
                ShellBarKey(monitor: main): ShellBarData(),
                ShellBarKey(monitor: side): ShellBarData(lanes: sideLanes)
            ],
            names: ["workspaces", "volume", "clock"]
        )
        defer { host.stop() }
        let mainSlots = host.slots(for: main)
        XCTAssertEqual(mainSlots.map(\.id), ["workspaces", "volume", "clock"])
        XCTAssertEqual(mainSlots.map(\.lane), [.leading, .leading, .trailing])
        XCTAssertEqual(mainSlots.first { $0.id == "clock" }?.priority, 0)

        let sideSlots = host.slots(for: side)
        XCTAssertEqual(sideSlots.map(\.id), ["clock", "volume"])
        XCTAssertEqual(sideSlots.map(\.lane), [.leading, .center])
        XCTAssertEqual(sideSlots.first { $0.id == "volume" }?.priority, 0)
    }

    func testADisplayThatSetsOneLaneKeepsTheProfileForTheOthers() {
        let host = makeHost(
            bars: [ShellBarKey(monitor: side): ShellBarData(lanes: ShellBarLanes(center: ["clock"]))],
            names: ["workspaces", "volume", "clock"]
        )
        defer { host.stop() }
        XCTAssertEqual(host.slots(for: side).map(\.id), ["workspaces", "volume", "clock"])
        XCTAssertEqual(host.slots(for: side).map(\.lane), [.leading, .leading, .center])
        XCTAssertEqual(host.displayLaneNames, ["clock"])
    }

    func testTheLayoutResolvesDisplayLanesOverTheProfile() {
        let layout = ShellBarLayout(
            leading: ["workspaces"], center: [], trailing: ["clock"], widgets: [],
            profile: "default", customized: false
        )
        XCTAssertEqual(layout.resolved(for: nil), layout)
        let resolved = layout.resolved(for: ShellBarLanes(center: ["clock"], trailing: [], priority: ["clock"]))
        XCTAssertEqual(resolved.leading, ["workspaces"])
        XCTAssertEqual(resolved.center, ["clock"])
        XCTAssertEqual(resolved.trailing, [])
        XCTAssertEqual(resolved.priority, ["clock"])
        XCTAssertEqual(resolved.lane(of: "clock"), .center)
    }

    func testOnlyADisplayThatSetsALaneCarriesLanes() {
        XCTAssertNil(ShellBarLanes(nil))
        XCTAssertNil(ShellBarLanes(MonitorBarSettings(monitorName: "Main")))
        let settings = MonitorBarSettings(monitorName: "Side", trailing: [])
        XCTAssertEqual(ShellBarLanes(settings), ShellBarLanes(trailing: []))
        XCTAssertEqual(settings.overriddenKeys, ["trailing"])
    }

    func testTheProfileDisplayOverrideWinsPerLane() {
        let base = MonitorBarSettings(monitorName: "Side", leading: ["a"], center: ["b"])
        let top = MonitorBarSettings(monitorName: "Side", center: [], trailing: ["c"])
        let merged = base.overlaid(by: top)
        XCTAssertEqual(merged.leading, ["a"])
        XCTAssertEqual(merged.center, [])
        XCTAssertEqual(merged.trailing, ["c"])
        XCTAssertNil(merged.priority)
    }

    func testLanesRoundTripThroughTheSettingsFile() throws {
        let defaults = try SettingsTOMLCodec.encode(.defaults())
        let row = """

        [[monitorBarOverrides]]
        id = "0B54A3C1-6E1B-4D5B-9A64-2F0D8A11C002"
        monitorDisplayUUID = "3EFD184C-D5D3-40EF-AF27-14C4222A467B"
        monitorName = "Example display"
        leading = ["clock"]
        center = []
        priority = ["clock", "volume"]

        """
        let file = Data((String(decoding: defaults, as: UTF8.self) + row).utf8)
        let export = try SettingsTOMLCodec.decode(file)
        let override = try XCTUnwrap(export.monitorBarSettings.first)
        XCTAssertEqual(override.leading, ["clock"])
        XCTAssertEqual(override.center, [])
        XCTAssertNil(override.trailing)
        XCTAssertEqual(override.priority, ["clock", "volume"])
        let saved = try SettingsTOMLCodec.encode(export, preservingUnknownKeysFrom: file)
        XCTAssertEqual(try SettingsTOMLCodec.decode(saved), export)
        XCTAssertTrue(SettingsTOMLCodec.unknownKeyPaths(in: saved).isEmpty)
    }

    func testTheLaneFieldParsesNamesWithoutBlanksOrRepeats() {
        XCTAssertEqual(ShellDesktopBarLaneField.parse(" clock, ,volume,clock "), ["clock", "volume"])
        XCTAssertEqual(ShellDesktopBarLaneField.parse(""), [])
        XCTAssertEqual(ShellDesktopBarLaneField.text(["a", "b"]), "a, b")
    }
}
