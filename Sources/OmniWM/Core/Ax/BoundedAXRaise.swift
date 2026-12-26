// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation

// Bounds one AXRaise with a messaging timeout. A busy app otherwise holds the calling
// thread for the default AX timeout of about six seconds. The app still raises the window
// when it handles the message late.
struct BoundedAXRaise: Sendable {
    struct Messaging: Sendable {
        var setTimeout: @Sendable (AXUIElement, Float) -> Void = { _ = AXUIElementSetMessagingTimeout($0, $1) }
        var performRaise: @Sendable (AXUIElement) -> AXError = {
            performAXAction($0, kAXRaiseAction as CFString, noteKey: "performRaiseFailed")
        }
    }

    // The app's AX thread bounds frame writes to the same element with this timeout. A raise
    // leaves it in force, because a reset to the default could unbound a write in progress.
    static let restingTimeout = AXFrameMessenger.frameWriteTimeout

    let timeout: Float
    let messaging: Messaging

    static func main(_ messaging: Messaging = Messaging()) -> BoundedAXRaise {
        BoundedAXRaise(timeout: AXWindowService.synchronousReadMessagingTimeout, messaging: messaging)
    }

    static func worker(_ messaging: Messaging = Messaging()) -> BoundedAXRaise {
        BoundedAXRaise(timeout: restingTimeout, messaging: messaging)
    }

    func callAsFunction(_ element: AXUIElement) -> AXError {
        messaging.setTimeout(element, timeout)
        defer {
            if timeout != Self.restingTimeout { messaging.setTimeout(element, Self.restingTimeout) }
        }
        return messaging.performRaise(element)
    }
}
