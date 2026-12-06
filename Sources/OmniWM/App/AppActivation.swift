// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
protocol ApplicationActivating: AnyObject {
    func activate()
}

extension NSApplication: ApplicationActivating {}

// One place for "bring OmniWM forward". `activate(ignoringOtherApps:)` is deprecated and its
// flag has no effect on macOS 14 and later, so every call site uses the cooperative form.
@MainActor
enum AppActivation {
    static func activate(_ application: any ApplicationActivating = NSApplication.shared) {
        application.activate()
    }
}
