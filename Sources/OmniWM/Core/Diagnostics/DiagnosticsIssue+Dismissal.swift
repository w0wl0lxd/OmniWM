// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension DiagnosticsIssue {
    // The persisted key of a dismissible issue, or nil when the user cannot dismiss it.
    // The key includes the data that the issue reports, so a changed list shows the issue again.
    var dismissalKey: String? {
        switch kind {
        case let .windowTilingConflict(settings):
            "\(id):\(settings.joined(separator: "|"))"
        default:
            nil
        }
    }
}
