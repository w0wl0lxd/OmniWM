// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM

final class RecordingEdgePictureWindow: NiriEdgePictureWindow {
    var orderBackCount = 0
    var orderFrontCount = 0
    var windowServerOrders: [UInt32?] = []

    override func orderBack(_ sender: Any?) {
        orderBackCount += 1
        super.orderBack(sender)
    }

    override func orderFrontRegardless() {
        orderFrontCount += 1
        super.orderFrontRegardless()
    }

    override func orderInWindowServer(below target: UInt32?) {
        windowServerOrders.append(target)
    }

    override func moveInWindowServer(to _: CGRect) -> Bool {
        true
    }
}
