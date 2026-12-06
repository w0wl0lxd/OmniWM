// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// One result shape for the small facts about the session: whether Overview is open, whether the screen
// is locked and whether the system appearance is light or dark.
public enum IPCEnvironmentTopic: String, Codable, CaseIterable, Equatable, Sendable {
    case overview
    case session
    case appearance
}

public enum IPCEnvironmentState: String, Codable, CaseIterable, Equatable, Sendable {
    case open
    case closed
    case locked
    case unlocked
    case light
    case dark
}

public struct IPCEnvironmentResult: Codable, Equatable, Sendable {
    public let topic: IPCEnvironmentTopic
    public let state: IPCEnvironmentState

    public init(topic: IPCEnvironmentTopic, state: IPCEnvironmentState) {
        self.topic = topic
        self.state = state
    }

    public init(overviewOpen: Bool) {
        self.init(topic: .overview, state: overviewOpen ? .open : .closed)
    }

    public init(screenLocked: Bool) {
        self.init(topic: .session, state: screenLocked ? .locked : .unlocked)
    }

    public init(dark: Bool) {
        self.init(topic: .appearance, state: dark ? .dark : .light)
    }
}

extension IPCSubscriptionChannel {
    public var environmentTopic: IPCEnvironmentTopic? {
        switch self {
        case .overview: .overview
        case .session: .session
        case .appearance: .appearance
        case .focus,
             .workspaceBar,
             .activeWorkspace,
             .focusedMonitor,
             .windowsChanged,
             .displayChanged,
             .layoutChanged,
             .shellWidgets: nil
        }
    }
}

extension IPCQueryName {
    public var environmentTopic: IPCEnvironmentTopic? {
        switch self {
        case .overview: .overview
        case .session: .session
        case .appearance: .appearance
        case .workspaceBar,
             .activeWorkspace,
             .focusedMonitor,
             .apps,
             .focusedWindow,
             .windows,
             .unmanagedWindows,
             .workspaces,
             .displays,
             .rules,
             .ruleActions,
             .queries,
             .commands,
             .subscriptions,
             .capabilities,
             .metrics,
             .shellWidgets: nil
        }
    }
}
