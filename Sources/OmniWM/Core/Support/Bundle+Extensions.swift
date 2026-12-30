// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension Bundle {
    var appVersion: String? {
        infoDictionary?["CFBundleShortVersionString"] as? String
    }

    var appDisplayVersion: String? {
        guard let version = appVersion else { return nil }
        guard let tag = canaryReleaseTag else { return version }
        let parts = tag.split(separator: "-")
        guard parts.count > 1 else { return version }
        return "\(version)-canary-\(parts[1])"
    }

    var canaryReleaseTag: String? {
        guard let tag = infoDictionary?["OMNIWMCanaryTag"] as? String,
              GitHubRelease.isCanaryTag(tag)
        else { return nil }
        return tag
    }

    var releaseVersion: ReleaseVersion? {
        appVersion.flatMap(ReleaseVersion.init)
    }
}
