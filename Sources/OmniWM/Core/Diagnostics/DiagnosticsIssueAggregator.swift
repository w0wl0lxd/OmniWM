// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
enum DiagnosticsIssueAggregator {
    static func applicableIssues(
        controller: WMController,
        systemHotkeyQuery: HotkeyAdvisoryDetector.SystemHotkeyQuery = HotkeyAdvisoryDetector.liveSystemHotkeyQuery,
        windowTilingProbe: WindowTilingSettingsProbe = WindowTilingSettingsProbe()
    ) -> [DiagnosticsIssue] {
        var issues: [DiagnosticsIssue] = []

        if !controller.accessibilityPermissionGranted {
            issues.append(DiagnosticsIssue(kind: .accessibilityNotGranted))
        }

        let hotkeyIssues = controller.hotkeyRegistrationFailures
            .sorted { $0.key.displayName < $1.key.displayName }
            .map { failure in
                DiagnosticsIssue(kind: .hotkeyRegistration(command: failure.key.displayName, reason: failure.value))
            }
        issues.append(contentsOf: hotkeyIssues)

        issues.append(contentsOf: HotkeyAdvisoryDetector.issues(
            currentBindings: controller.settings.hotkeyBindings,
            defaults: HotkeyBindingRegistry.defaults(),
            systemHotkeyQuery: systemHotkeyQuery
        ))

        issues.append(contentsOf: SidedHyperBindingDetector.issues(
            currentBindings: controller.settings.hotkeyBindings
        ))

        let monitors = Monitor.current()
        issues.append(contentsOf: DisplayEnvironmentDiagnostics.issues(
            monitors: monitors,
            spacesMode: controller.displaySpacesMode
        ))

        issues.append(contentsOf: windowTilingIssues(probe: windowTilingProbe))

        issues.append(contentsOf: SettingsConfigDiagnostics.issues(
            directoryURL: controller.settings.settingsFileURL.deletingLastPathComponent(),
            notice: controller.settings.configNotice,
            monitors: monitors
        ))

        let dismissed = controller.settings.runtimeState.dismissedDiagnostics
        // Drop dismissals that no live issue uses, so the stored set stays small.
        let liveKeys = Set(issues.compactMap(\.dismissalKey))
        if !dismissed.isSubset(of: liveKeys) {
            controller.settings.runtimeState.dismissedDiagnostics = dismissed.intersection(liveKeys)
        }
        return issues.filter { issue in
            issue.dismissalKey.map { !dismissed.contains($0) } ?? true
        }
    }

    static func windowTilingIssues(probe: WindowTilingSettingsProbe) -> [DiagnosticsIssue] {
        probe.refresh()
        let names = probe.enabledSettings.map(\.localizedName)
        guard !names.isEmpty else { return [] }
        return [DiagnosticsIssue(kind: .windowTilingConflict(settings: names))]
    }
}
