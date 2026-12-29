// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct RuntimeQuakeTerminalFrame: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(frame: CGRect) {
        x = frame.origin.x
        y = frame.origin.y
        width = frame.size.width
        height = frame.size.height
    }

    var frame: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

enum MonitorSetupStatus: String, Codable, Equatable, Sendable {
    case notPresented
    case dismissed
    case completed
}

struct LauncherLaunch: Codable, Equatable, Sendable {
    let date: Date
    let foldedQuery: String
}

struct LauncherShortcut: Codable, Equatable, Sendable {
    let targetID: String
    let displayName: String
    let lastUsed: Date
}

struct InactiveDimmingRecord: Codable, Equatable, Sendable {
    let windowId: UInt32
    let pid: Int32
    let start: UInt64
}

struct RuntimeCommunityUpdates: Codable, Equatable, Sendable {
    let source: String
    let count: Int
}

struct RuntimeState: Codable, Equatable, Sendable {
    var windowRestoreCatalog: PersistedWindowRestoreCatalog?
    var updaterLastCheckedAt: Date?
    var communityLastCheckedAt: Date?
    var communityUpdates: RuntimeCommunityUpdates?
    var updaterSkippedReleaseTag: String?
    var commandPaletteLastMode: String?
    var commandPaletteViewStyles: [String: LauncherViewStyle]?
    var launcherLaunches: [String: [LauncherLaunch]]?
    var launcherShortcuts: [String: LauncherShortcut]?
    var launcherHiddenSuggestions: [String]?
    var unifiedSearchPickHistory: UnifiedSearchPickHistory?
    var quakeTerminalUseCustomFrame: Bool?
    var quakeTerminalCustomFrame: RuntimeQuakeTerminalFrame?
    var welcomePresented: Bool?
    var screenRecordingPromptDeclined: Bool?
    var monitorSetupStatus: MonitorSetupStatus?
    var answeredDisplayArrangements: [String]?
    var launchOverlayPlayedVersion: String?
    var appVolumes: [String: AppVolumeSetting]?
    var menuBarHideHold: MenuBarHideHold?
    var statusItemDisplay: CGDirectDisplayID?
    var inactiveDimmingRecords: [InactiveDimmingRecord]?
}
