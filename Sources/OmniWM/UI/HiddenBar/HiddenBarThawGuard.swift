// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct HiddenBarThawConflict: LocalizedError, Equatable {
    var errorDescription: String? {
        String(localized: "Hidden Bar can’t be enabled while Thaw is running")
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
        if runningBundleIDs().contains(thawBundleID) {
            Log.thaw.notice("Blocked enabling Hidden Bar because Thaw (\(thawBundleID)) is running")
            throw HiddenBarThawConflict()
        }
    }
}
