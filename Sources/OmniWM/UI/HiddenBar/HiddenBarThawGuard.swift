// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct HiddenBarThawConflict: LocalizedError, Equatable {
    var errorDescription: String? {
        String(
            localized: "Hidden Bar can’t be enabled while Thaw is running. Quit Thaw, then enable Hidden Bar again."
        )
    }

    var recoverySuggestion: String? {
        String(
            localized: "Hidden Bar hides items through Control Center, which stops Thaw from seeing them. Quit Thaw, then enable Hidden Bar again."
        )
    }
}

enum HiddenBarThawGuard {
    // Checked on this host with mdls: /Applications/Thaw.app has kMDItemCFBundleIdentifier "com.stonerl.Thaw".
    static let thawBundleID = "com.stonerl.Thaw"

    @MainActor
    static func check(
        table: String,
        key: String,
        value: some Encodable,
        runningBundleIDs: () -> Set<String> = { HiddenBarRunningAppsSnapshot.current().bundleIDs }
    ) throws {
        guard table == "hiddenBar", key == "enabled", (value as? Bool) == true else { return }
        if runningBundleIDs().contains(thawBundleID) { throw HiddenBarThawConflict() }
    }

    // A reset of the hiddenBar table returns `enabled` to the style default, which is on.
    @MainActor
    static func checkReset(
        table: String,
        runningBundleIDs: () -> Set<String> = { HiddenBarRunningAppsSnapshot.current().bundleIDs }
    ) throws {
        guard table == "hiddenBar" else { return }
        if runningBundleIDs().contains(thawBundleID) { throw HiddenBarThawConflict() }
    }

    // Covers a hand edit of shell.toml and a profile switch, which skip the edit entry points.
    @MainActor
    static func blocksEnabled(
        runningBundleIDs: () -> Set<String> = { HiddenBarRunningAppsSnapshot.current().bundleIDs }
    ) -> Bool {
        runningBundleIDs().contains(thawBundleID)
    }
}
