// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

extension AppDelegate {
    func startOfferingDisplayArrangement(controller: WMController) {
        displayArrangementNoticeController?.close()
        let notice = DisplayArrangementNoticeController(
            settings: controller.settings, ownedWindowRegistry: controller.ownedWindowRegistry
        )
        displayArrangementNoticeController = notice
        controller.serviceLifecycleManager.offerDisplayArrangement = { [weak self, weak notice] desk in
            let isTaken = self?.welcomeWindowController.isVisible == true
                || self?.settingsConfigNoticeController?.issue != nil
            notice?.offer(for: isTaken ? nil : desk)
        }
        controller.serviceLifecycleManager.reconcileDisplayArrangement()
    }
}
