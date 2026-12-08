// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

final class TabRailAppearanceTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 22, height: 80)

    func testDefaultAppearanceResolvesToTheCurrentConstants() {
        let appearance = TabRailAppearance.default

        XCTAssertEqual(appearance.segmentWidth, TabRailMetrics.segmentWidth)
        XCTAssertEqual(appearance.segmentGap, TabRailMetrics.preferredSegmentGap)
        XCTAssertNil(appearance.activeColor)
        XCTAssertNil(appearance.inactiveColor)
        XCTAssertEqual(appearance.trackWidth, TabRailMetrics.totalWidth)
        XCTAssertEqual(TabRailStyle.compact.reservedWidth, TabRailMetrics.totalWidth)
        XCTAssertEqual(TabRailStyle.compact.hitWidth, TabRailMetrics.hitWidth)
        XCTAssertEqual(TabRailStyle.appIcons.reservedWidth, 28)
        XCTAssertEqual(SettingsExport.TabRail().appearance, appearance)
        XCTAssertEqual(SettingsExport.defaults().tabRailAppearance, SettingsExport.TabRail())
    }

    func testDefaultAppearanceLeavesTheRailLayoutUnchanged() {
        let implicit = TabRailLayout(tabCount: 4, bounds: bounds)
        let explicit = TabRailLayout(tabCount: 4, bounds: bounds, appearance: .default)

        XCTAssertEqual(implicit, explicit)
        XCTAssertEqual(implicit.barRect.width, TabRailMetrics.totalWidth)
        XCTAssertEqual(implicit.items.first?.pillRect.width, TabRailMetrics.segmentWidth)
        XCTAssertEqual(
            TabRailLayout.fittedHeight(tabCount: 3, availableHeight: 800),
            TabRailLayout.fittedHeight(tabCount: 3, availableHeight: 800, appearance: .default)
        )
    }

    func testSegmentWidthWidensTheTrackAndTheReservedWidth() {
        let appearance = TabRailAppearance(segmentWidth: 6)
        let style = TabRailStyle(appIcons: false, appearance: appearance)
        let layout = TabRailLayout(tabCount: 4, bounds: bounds, appearance: appearance)

        XCTAssertEqual(appearance.trackWidth, TabRailMetrics.totalWidth + 3)
        XCTAssertEqual(style.reservedWidth, TabRailMetrics.totalWidth + 3)
        XCTAssertEqual(layout.barRect.width, TabRailMetrics.totalWidth + 3)
        XCTAssertEqual(layout.items.first?.pillRect.width, 6)
        XCTAssertEqual(TabRailStyle(appIcons: true, appearance: appearance).reservedWidth, 28)
    }

    func testSegmentGapChangesTheFittedHeight() {
        let tight = TabRailAppearance(segmentGap: 0)
        let wide = TabRailAppearance(segmentGap: 10)
        let preferred = TabRailMetrics.preferredSegmentHeight

        XCTAssertEqual(TabRailLayout.fittedHeight(tabCount: 3, availableHeight: 800, appearance: tight), preferred * 3)
        XCTAssertEqual(
            TabRailLayout.fittedHeight(tabCount: 3, availableHeight: 800, appearance: wide),
            preferred * 3 + 20
        )
        XCTAssertEqual(
            TabRailStyle(appIcons: false, appearance: wide).fittedHeight(tabCount: 3, availableHeight: 800),
            preferred * 3 + 20
        )
    }

    func testCustomColorsReplaceTheSystemColors() throws {
        let active = try XCTUnwrap(AppThemeColor(hex: "#957fb8"))
        let inactive = try XCTUnwrap(AppThemeColor(hex: "#54546d"))
        let appearance = TabRailAppearance(activeColor: active, inactiveColor: inactive)

        let selected = try XCTUnwrap(appearance.selectedColor(hovered: false).usingColorSpace(.sRGB))
        XCTAssertEqual(selected.redComponent, CGFloat(active.red) / 255, accuracy: 0.001)
        XCTAssertEqual(selected.greenComponent, CGFloat(active.green) / 255, accuracy: 0.001)
        XCTAssertEqual(selected.blueComponent, CGFloat(active.blue) / 255, accuracy: 0.001)
        XCTAssertEqual(selected.alphaComponent, 1, accuracy: 0.001)

        let unselected = try XCTUnwrap(
            appearance.unselectedColor(hovered: false, railHovered: false).usingColorSpace(.sRGB)
        )
        XCTAssertEqual(unselected.redComponent, CGFloat(inactive.red) / 255, accuracy: 0.001)
        XCTAssertEqual(unselected.blueComponent, CGFloat(inactive.blue) / 255, accuracy: 0.001)

        let system = TabRailAppearance.default
        XCTAssertEqual(system.selectedColor(hovered: true), TabRailMetrics.selectedColor(hovered: true))
        XCTAssertEqual(
            system.unselectedColor(hovered: false, railHovered: true),
            TabRailMetrics.unselectedColor(hovered: false, railHovered: true)
        )
    }

    func testHoverBrightensOpaqueCustomColors() throws {
        let active = try XCTUnwrap(AppThemeColor(hex: "#957fb8"))
        let inactive = try XCTUnwrap(AppThemeColor(hex: "#54546d"))
        let appearance = TabRailAppearance(activeColor: active, inactiveColor: inactive)

        let idle = try XCTUnwrap(appearance.unselectedColor(hovered: false, railHovered: false).usingColorSpace(.sRGB))
        let railHover = try XCTUnwrap(appearance.unselectedColor(hovered: false, railHovered: true)
            .usingColorSpace(.sRGB))
        let hover = try XCTUnwrap(appearance.unselectedColor(hovered: true, railHovered: true).usingColorSpace(.sRGB))
        XCTAssertGreaterThan(railHover.redComponent, idle.redComponent)
        XCTAssertGreaterThan(hover.redComponent, railHover.redComponent)

        let selected = try XCTUnwrap(appearance.selectedColor(hovered: false).usingColorSpace(.sRGB))
        let selectedHover = try XCTUnwrap(appearance.selectedColor(hovered: true).usingColorSpace(.sRGB))
        XCTAssertGreaterThan(selectedHover.greenComponent, selected.greenComponent)
        XCTAssertLessThanOrEqual(selectedHover.alphaComponent, 1)
    }

    func testAppearanceClampsOutOfRangeAndNonfiniteValues() {
        let clamped = TabRailAppearance(segmentWidth: 99, segmentGap: -3)
        XCTAssertEqual(clamped.segmentWidth, TabRailAppearance.segmentWidthRange.upperBound)
        XCTAssertEqual(clamped.segmentGap, TabRailAppearance.segmentGapRange.lowerBound)

        let nonfinite = TabRailAppearance(segmentWidth: .nan, segmentGap: .infinity)
        XCTAssertEqual(nonfinite.segmentWidth, TabRailMetrics.segmentWidth)
        XCTAssertEqual(nonfinite.segmentGap, TabRailMetrics.preferredSegmentGap)

        let export = SettingsExport.TabRail(segmentWidth: 0, segmentGap: 400, activeColor: "red", inactiveColor: "")
        XCTAssertEqual(export.segmentWidth, 1)
        XCTAssertEqual(export.segmentGap, 16)
        XCTAssertEqual(export.activeColor, "red")
        XCTAssertNil(export.inactiveColor)
        XCTAssertNil(TabRailAppearance(activeColor: export.activeColor.flatMap { AppThemeColor(hex: $0) }).activeColor)
    }

    func testTOMLDecodeReadsColorsAndClampsWidth() throws {
        let data = try tomlData(replacingTabRailSectionWith: """
        [appearance.tabRail]
        segmentWidth = 40
        segmentGap = 6
        activeColor = "#957FB8"
        inactiveColor = "not a color"
        """)

        let tabRail = try SettingsTOMLCodec.decode(data).tabRailAppearance

        XCTAssertEqual(tabRail.segmentWidth, 12)
        XCTAssertEqual(tabRail.segmentGap, 6)
        XCTAssertEqual(tabRail.activeColor, "#957fb8")
        XCTAssertEqual(tabRail.inactiveColor, "not a color")
        XCTAssertNil(SettingsExport.TabRail(inactiveColor: tabRail.inactiveColor).appearance.inactiveColor)
    }

    func testMissingTabRailTableDecodesToDefaults() throws {
        let data = try tomlData(replacingTabRailSectionWith: "")

        XCTAssertEqual(try SettingsTOMLCodec.decode(data).tabRailAppearance, SettingsExport.TabRail())
    }

    func testCustomAppearanceRoundTripsThroughTOML() throws {
        var export = SettingsExport.defaults()
        export.tabRailAppearance = SettingsExport.TabRail(
            segmentWidth: 5, segmentGap: 2, activeColor: "#957fb8", inactiveColor: "#54546d"
        )

        let data = try SettingsTOMLCodec.encode(export)

        XCTAssertEqual(try SettingsTOMLCodec.decode(data), export)
        XCTAssertFalse(SettingsTOMLCodec.unknownKeyPaths(in: data).contains { $0.hasPrefix("appearance.tabRail") })
    }

    @MainActor
    func testStorePersistsAndImportsTheAppearance() throws {
        let settings = makeSettings()
        XCTAssertEqual(settings.tabRailAppearance, SettingsExport.TabRail())

        let custom = SettingsExport.TabRail(segmentWidth: 7, activeColor: "#112233")
        settings.tabRailAppearance = custom

        XCTAssertEqual(settings.toExport().tabRailAppearance, custom)
        let saved = try SettingsTOMLCodec.decode(SettingsTOMLCodec.encode(settings.toExport()))
        XCTAssertEqual(saved.tabRailAppearance, custom)

        var values = saved
        values.tabRailAppearance = SettingsExport.TabRail()
        settings.applyExport(values)
        XCTAssertEqual(settings.tabRailAppearance, SettingsExport.TabRail())
    }

    @MainActor
    func testControllerReservesTheConfiguredWidthInBothEngines() throws {
        let settings = makeSettings()
        settings.borders.enabled = false
        settings.workspaceBar.enabled = false
        let controller = WMController(settings: settings)
        defer { controller.layoutRefreshController.resetState() }
        controller.niriLayoutHandler.enableNiriLayout()
        controller.dwindleLayoutHandler.enableDwindleLayout()
        let niri = try XCTUnwrap(controller.niriEngine)
        let dwindle = try XCTUnwrap(controller.dwindleEngine)
        XCTAssertEqual(niri.renderStyle.tabIndicatorWidth, 10)
        XCTAssertEqual(dwindle.tabRailWidth, 10)

        controller.setTabRailAppearance(SettingsExport.TabRail(segmentWidth: 6))

        XCTAssertEqual(settings.tabRailAppearance.segmentWidth, 6)
        XCTAssertEqual(controller.tabRailStyle.reservedWidth, 13)
        XCTAssertEqual(niri.renderStyle.tabIndicatorWidth, 13)
        XCTAssertEqual(dwindle.tabRailWidth, 13)

        controller.setTabRailAppIcons(true)
        XCTAssertEqual(niri.renderStyle.tabIndicatorWidth, 28)
        controller.setTabRailAppIcons(false)
        XCTAssertEqual(niri.renderStyle.tabIndicatorWidth, 13)

        controller.setTabRailAppearance(SettingsExport.TabRail())
        XCTAssertEqual(niri.renderStyle.tabIndicatorWidth, 10)
        XCTAssertEqual(dwindle.tabRailWidth, 10)
    }

    @MainActor
    func testUpdatingAppIconsStyleDoesNotLeakDuplicateIconSubviews() {
        let view = TabRailView(frame: CGRect(x: 0, y: 0, width: 28, height: 120), motionPolicy: MotionPolicy())
        let tabs = [
            TabRailTabInfo(visualIndex: 0, token: nil, windowId: 1, appName: "A", title: "One", isActive: true),
            TabRailTabInfo(visualIndex: 1, token: nil, windowId: 2, appName: "B", title: "Two", isActive: false)
        ]

        view.update(tabs: tabs, activeVisualIndex: 0, style: TabRailStyle(kind: .appIcons, appearance: .default))
        XCTAssertEqual(view.subviews.count, 2)

        view.update(
            tabs: tabs,
            activeVisualIndex: 0,
            style: TabRailStyle(kind: .appIcons, appearance: TabRailAppearance(segmentWidth: 6))
        )
        XCTAssertEqual(view.subviews.count, 2)

        view.update(tabs: tabs, activeVisualIndex: 0, style: .compact)
        XCTAssertEqual(view.subviews.count, 1)
    }

    @MainActor
    func testNarrowSegmentOverlayBuildsValidRoundedRectPathWithoutCornerOverflow() throws {
        let overlay = TabRailTrackOverlayView(
            frame: CGRect(x: 0, y: 0, width: 8, height: 80),
            motionPolicy: MotionPolicy()
        )
        let appearance = TabRailAppearance(segmentWidth: 1)
        let layout = TabRailLayout(
            tabCount: 2,
            bounds: CGRect(x: 0, y: 0, width: 22, height: 80),
            activeVisualIndex: 0,
            scale: 2,
            appearance: appearance
        )
        overlay.railAppearance = appearance
        overlay.update(layout: layout, activeVisualIndex: 0, hoveredVisualIndex: nil, railHovered: false)

        let path = try XCTUnwrap(overlay.segmentLayers[0]?.path)
        XCTAssertFalse(path.isEmpty)
        XCTAssertEqual(path.boundingBoxOfPath.width, 1, accuracy: 0.5)
    }

    private func tomlData(replacingTabRailSectionWith section: String) throws -> Data {
        let text = String(decoding: try SettingsTOMLCodec.encode(.defaults()), as: UTF8.self)
        var kept: [String] = []
        var skipping = false
        for line in text.components(separatedBy: "\n") {
            if line == "[appearance.tabRail]" {
                skipping = true
                continue
            }
            if skipping, line.hasPrefix("[") { skipping = false }
            if !skipping { kept.append(line) }
        }
        return Data((kept.joined(separator: "\n") + "\n" + section + "\n").utf8)
    }

    @MainActor
    private func makeSettings() -> SettingsStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMTabRailAppearanceTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return SettingsStore(
            persistence: SettingsFilePersistence(
                directory: directory.appendingPathComponent("config"), startWatching: false, deferSaves: false
            ),
            runtimeState: RuntimeStateStore(directory: directory.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: false
        )
    }
}
