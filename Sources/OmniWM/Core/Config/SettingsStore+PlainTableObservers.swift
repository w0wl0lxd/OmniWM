// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

extension SettingsStore {
    func connectSectionObservers() {
        focus.onChange = { [weak self] in self?.scheduleSave() }
        pointer.onChange = { [weak self] in self?.pointerSettingsDidChange() }
        monitors.onChange = { [weak self] in self?.scheduleSave() }
        gaps.onChange = { [weak self] in self?.layoutConfigurationDidChange() }
        niri.onChange = { [weak self] in self?.scheduleSave() }
        dwindle.onChange = { [weak self] in self?.scheduleSave() }
        gestures.onChange = { [weak self] in
            self?.pointerSettingsDidChange()
            self?.notifyTrackpadAvailabilityIfChanged()
        }
        workspaceBar.onChange = { [weak self] in self?.layoutConfigurationDidChange() }
        workspaceBar.onNotificationBadgesChange = { [weak self] in self?.scheduleSave() }
        island.onChange = { [weak self] in self?.scheduleSave() }
        shellPermissions.onChange = { [weak self] in self?.scheduleSave() }
        appTheming.onChange = { [weak self] in self?.scheduleSave() }
        workspaces.onChange = { [weak self] in self?.workspacesDidChange(configuredNamesChanged: $0) }
        borders.onChange = { [weak self] in self?.layoutConfigurationDidChange() }
        overview.onChange = { [weak self] in
            self?.scheduleSave()
            self?.notifyTrackpadAvailabilityIfChanged()
        }
        scheduleSaveOnPlainTableChanges()
    }

    func scheduleSaveOnPlainTableChanges() {
        statusBar.onChange = { [weak self] in self?.scheduleSave() }
        statusMenu.onChange = { [weak self] in self?.scheduleSave() }
        windowSwitcher.onChange = { [weak self] in self?.scheduleSave() }
        keyboardModes.onChange = { [weak self] in self?.scheduleSave() }
        commandPalette.onChange = { [weak self] in self?.scheduleSave() }
        hiddenBar.onChange = { [weak self] in self?.scheduleSave() }
        clipboard.onChange = { [weak self] in self?.scheduleSave() }
        quakeTerminal.onChange = { [weak self] in self?.scheduleSave() }
    }
}
