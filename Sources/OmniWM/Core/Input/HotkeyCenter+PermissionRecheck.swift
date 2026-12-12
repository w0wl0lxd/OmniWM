// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

extension HotkeyCenter {
    @discardableResult
    func retryEventTapAfterPermissionChange(
        inputMonitoringGranted: () -> Bool = HotkeyCenter.inputMonitoringAccessGranted
    ) -> Bool {
        let tapWanted = keyboardTapRequiredOutsideModes
            || !keyboardModeTable.isEmpty
            || !namedKeyModes.isEmpty
            || heldTapKeys.hasSuppressedKeys
            || registrationFailures.values.contains(.requiresInputMonitoring)
        guard isRunning, hyperTriggerTap == nil, tapWanted, inputMonitoringGranted() else { return false }
        refreshCommandHotkeyRegistrations()
        return true
    }
}

extension WMController {
    func recheckInputPermissions(
        inputMonitoringGranted: () -> Bool = HotkeyCenter.inputMonitoringAccessGranted
    ) {
        hotkeys.retryEventTapAfterPermissionChange(inputMonitoringGranted: inputMonitoringGranted)
        refreshHotkeyFailureSnapshots()
        refreshDiagnosticsIssues()
    }
}
