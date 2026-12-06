// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension SettingsExport {
    struct TabRail: Codable, Equatable {
        var segmentWidth: Double
        var segmentGap: Double
        var activeColor: String?
        var inactiveColor: String?

        init(
            segmentWidth: Double = Double(TabRailMetrics.segmentWidth),
            segmentGap: Double = Double(TabRailMetrics.preferredSegmentGap),
            activeColor: String? = nil,
            inactiveColor: String? = nil
        ) {
            self.segmentWidth = Self.normalized(
                segmentWidth, range: TabRailAppearance.segmentWidthRange, fallback: TabRailMetrics.segmentWidth
            )
            self.segmentGap = Self.normalized(
                segmentGap, range: TabRailAppearance.segmentGapRange, fallback: TabRailMetrics.preferredSegmentGap
            )
            self.activeColor = Self.normalizedHex(activeColor)
            self.inactiveColor = Self.normalizedHex(inactiveColor)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let width = try container.decodeIfPresent(Double.self, forKey: .segmentWidth)
            let gap = try container.decodeIfPresent(Double.self, forKey: .segmentGap)
            let active = try container.decodeIfPresent(String.self, forKey: .activeColor)
            let inactive = try container.decodeIfPresent(String.self, forKey: .inactiveColor)
            self.init(
                segmentWidth: width ?? Double(TabRailMetrics.segmentWidth),
                segmentGap: gap ?? Double(TabRailMetrics.preferredSegmentGap),
                activeColor: active,
                inactiveColor: inactive
            )
        }

        var appearance: TabRailAppearance {
            TabRailAppearance(
                segmentWidth: CGFloat(segmentWidth),
                segmentGap: CGFloat(segmentGap),
                activeColor: activeColor.flatMap { AppThemeColor(hex: $0) },
                inactiveColor: inactiveColor.flatMap { AppThemeColor(hex: $0) }
            )
        }

        private static func normalized(_ value: Double, range: ClosedRange<CGFloat>, fallback: CGFloat) -> Double {
            guard value.isFinite else { return Double(fallback) }
            return min(max(value, Double(range.lowerBound)), Double(range.upperBound))
        }

        private static func normalizedHex(_ text: String?) -> String? {
            guard let text else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
            return AppThemeColor(hex: trimmed) == nil ? nil : trimmed
        }
    }
}
