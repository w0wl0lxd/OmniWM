// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension AppDelegate {
    public func application(_: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls {
                await OmniWMURLHandler.live.handle(url)
            }
        }
    }
}
