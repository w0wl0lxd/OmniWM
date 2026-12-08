// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import TOML

// One numeric setting whose file value OmniWM replaces with the nearest allowed value on load.
struct SettingsClampEntry: Equatable, Sendable {
    let key: String
    let value: String
    let applied: String
}

// Reads the raw settings file and lists each numeric value that load clamps. It never changes
// the file or the live settings. The limits come from the same constants as the setting setters.
enum SettingsClampReport {
    private struct Rule: Sendable {
        let path: [String]
        let isInteger: Bool
        let normalize: @Sendable (Double) -> Double

        init(_ key: String, range: ClosedRange<Double>) {
            path = key.split(separator: ".").map(String.init)
            isInteger = false
            normalize = { min(max($0, range.lowerBound), range.upperBound) }
        }

        init(_ key: String, range: ClosedRange<Int>) {
            path = key.split(separator: ".").map(String.init)
            isInteger = true
            normalize = { min(max($0, Double(range.lowerBound)), Double(range.upperBound)) }
        }

        init(_ key: String, normalize: @escaping @Sendable (Double) -> Double) {
            path = key.split(separator: ".").map(String.init)
            isInteger = false
            self.normalize = normalize
        }

        var key: String {
            path.joined(separator: ".")
        }
    }

    private static let rules: [Rule] = [
        Rule("gestures.scrollSensitivity", range: GestureSettings.scrollSensitivityRange),
        Rule("gestures.mouseWheelSensitivity", normalize: GestureSettings.normalizedMouseWheelSensitivity),
        Rule("gestures.workspaceSwipeSensitivity", range: GestureSettings.workspaceSwipeSensitivityRange),
        Rule("gestures.windowMoveSensitivity", range: GestureSettings.windowGestureSensitivityRange),
        Rule("gestures.windowGestureSensitivity", range: GestureSettings.windowGestureSensitivityRange),
        Rule("gestures.wheelActionCooldownMs", range: GestureSettings.wheelActionCooldownRange),
        Rule("gestures.dragEdgeScrollDelayMs", range: GestureSettings.dragEdgeScrollDelayRange),
        Rule("gestures.dragEdgeZoneWidth", range: GestureSettings.dragEdgeZoneWidthRange),
        Rule("focus.edgeNavigationInterval", range: FocusSettings.edgeNavigationIntervalRange),
        Rule("niri.resizeStepPercent", range: NiriSettings.resizeStepPercentRange),
        Rule("niri.overscrollVisibleStripPercent", range: NiriSettings.overscrollVisibleStripPercentRange),
        Rule("niri.edgePeekPercent", range: NiriSettings.edgePeekPercentRange),
        Rule(
            "appearance.tabRail.segmentWidth",
            range: Double(TabRailAppearance.segmentWidthRange.lowerBound)
                ... Double(TabRailAppearance.segmentWidthRange.upperBound)
        ),
        Rule(
            "appearance.tabRail.segmentGap",
            range: Double(TabRailAppearance.segmentGapRange.lowerBound)
                ... Double(TabRailAppearance.segmentGapRange.upperBound)
        )
    ]

    static func entries(in data: Data) -> [SettingsClampEntry] {
        guard !data.isEmpty,
              let raw = try? TOMLDecoder().decode([String: TOMLNode].self, from: data)
        else { return [] }
        return entries(in: raw)
    }

    static func entries(in raw: [String: TOMLNode]) -> [SettingsClampEntry] {
        rules.compactMap { rule -> SettingsClampEntry? in
            guard let node = node(at: rule.path, in: raw),
                  let value = number(from: node),
                  value.isFinite
            else { return nil }
            let applied = rule.normalize(value)
            guard applied != value else { return nil }
            return SettingsClampEntry(
                key: rule.key,
                value: text(value, isInteger: rule.isInteger),
                applied: text(applied, isInteger: rule.isInteger)
            )
        }
        .sorted { $0.key < $1.key }
    }

    private static func node(at path: [String], in raw: [String: TOMLNode]) -> TOMLNode? {
        var table = raw
        for (index, component) in path.enumerated() {
            guard let node = table[component] else { return nil }
            if index == path.count - 1 { return node }
            guard case let .table(next) = node else { return nil }
            table = next
        }
        return nil
    }

    private static func number(from node: TOMLNode) -> Double? {
        switch node {
        case let .integer(value): Double(value)
        case let .float(value): value
        default: nil
        }
    }

    private static func text(_ value: Double, isInteger: Bool) -> String {
        if isInteger, let whole = Int64(exactly: value) { return String(whole) }
        return String(value)
    }
}
