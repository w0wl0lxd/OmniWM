// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation

extension AXWindowService {
    // Only a missing or disabled fullscreen button is overridden; every other floating reason stays.
    static func heuristicDisposition(
        for facts: AXWindowFacts,
        tilesStandardWindows: Bool
    ) -> AXWindowHeuristicDisposition {
        let base = heuristicDisposition(for: facts)
        guard tilesStandardWindows,
              base.disposition == .floating,
              !base.reasons.isEmpty,
              base.reasons.allSatisfy({ $0 == .missingFullscreenButton || $0 == .disabledFullscreenButton }),
              facts.appPolicy == .regular,
              facts.role == (kAXWindowRole as String),
              facts.subrole == (kAXStandardWindowSubrole as String),
              facts.hasCloseButton
        else {
            return base
        }
        return AXWindowHeuristicDisposition(disposition: .managed, reasons: [])
    }
}
