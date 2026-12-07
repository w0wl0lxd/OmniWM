// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct TabRailStyle: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case compact
        case appIcons
    }

    static let compact = TabRailStyle(kind: .compact)
    static let appIcons = TabRailStyle(kind: .appIcons)
    static let iconSize: CGFloat = 20
    static let iconRowHeight: CGFloat = 28

    var kind: Kind
    var appearance: TabRailAppearance

    init(kind: Kind, appearance: TabRailAppearance = .default) {
        self.kind = kind
        self.appearance = appearance
    }

    init(appIcons: Bool, appearance: TabRailAppearance = .default) {
        self.init(kind: appIcons ? .appIcons : .compact, appearance: appearance)
    }

    var isAppIcons: Bool {
        kind == .appIcons
    }

    var reservedWidth: CGFloat {
        switch kind {
        case .compact: appearance.trackWidth
        case .appIcons: 28
        }
    }

    var hitWidth: CGFloat {
        max(reservedWidth, TabRailMetrics.hitWidth)
    }

    func fittedHeight(tabCount: Int, availableHeight: CGFloat) -> CGFloat {
        switch kind {
        case .compact:
            TabRailLayout.fittedHeight(tabCount: tabCount, availableHeight: availableHeight, appearance: appearance)
        case .appIcons:
            min(max(0, availableHeight), CGFloat(max(0, tabCount)) * Self.iconRowHeight)
        }
    }
}
