// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

/// The widget lanes that one display overrides. A lane that is nil follows the profile.
struct ShellBarLanes: Equatable, Sendable {
    var leading: [String]?
    var center: [String]?
    var trailing: [String]?
    var priority: [String]?

    init(leading: [String]? = nil, center: [String]? = nil, trailing: [String]? = nil, priority: [String]? = nil) {
        self.leading = leading
        self.center = center
        self.trailing = trailing
        self.priority = priority
    }

    /// Nil when the display overrides no lane.
    init?(_ settings: MonitorBarSettings?) {
        guard let settings,
              settings.leading != nil || settings.center != nil || settings.trailing != nil
              || settings.priority != nil
        else { return nil }
        self.init(
            leading: settings.leading, center: settings.center, trailing: settings.trailing,
            priority: settings.priority
        )
    }

    /// Every widget name that the overrides place on the bar.
    var names: [String] {
        (leading ?? []) + (center ?? []) + (trailing ?? [])
    }

    func apply(
        to leading: inout [String], center: inout [String], trailing: inout [String], priority: inout [String]
    ) {
        leading = self.leading ?? leading
        center = self.center ?? center
        trailing = self.trailing ?? trailing
        priority = self.priority ?? priority
    }
}

extension ShellBarLayout {
    /// The layout that one display shows: the profile lanes, with the display's own lanes on top.
    func resolved(for lanes: ShellBarLanes?) -> ShellBarLayout {
        guard let lanes else { return self }
        var layout = self
        lanes.apply(to: &layout.leading, center: &layout.center, trailing: &layout.trailing, priority: &layout.priority)
        return layout
    }
}

extension ShellConfig {
    func resolved(for lanes: ShellBarLanes?) -> ShellConfig {
        guard let lanes else { return self }
        var config = self
        lanes.apply(to: &config.leading, center: &config.center, trailing: &config.trailing, priority: &config.priority)
        return config
    }
}
