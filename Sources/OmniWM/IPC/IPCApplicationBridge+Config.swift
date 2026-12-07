// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

extension IPCApplicationBridge {
    @MainActor
    static func configResponse(for request: IPCConfigRequest, id: String, controller: WMController) -> IPCResponse {
        IPCConfigRequestExecutor(controller: controller).response(for: request, id: id)
    }
}
