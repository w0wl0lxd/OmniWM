// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMAutomation
import OmniWMIPC
import SwiftUI

@MainActor
enum WorkspaceConfigurationDeletePolicy {
    static func canDelete(
        _ config: WorkspaceConfiguration,
        settings: SettingsStore,
        workspaceManager: WorkspaceManager
    ) -> Bool {
        if settings.workspaces.configurations.count <= 1 {
            return false
        }
        guard let workspaceId = workspaceManager.workspaceId(named: config.name) else { return true }
        return workspaceManager.entries(in: workspaceId).isEmpty
    }

    static func deleteHelp(
        _ config: WorkspaceConfiguration,
        settings: SettingsStore,
        workspaceManager: WorkspaceManager
    ) -> String {
        if settings.workspaces.configurations.count <= 1 {
            return "OmniWM requires at least one configured workspace"
        }
        guard let workspaceId = workspaceManager.workspaceId(named: config.name) else {
            return "Delete workspace"
        }
        return workspaceManager.entries(in: workspaceId).isEmpty
            ? "Delete workspace"
            : "Move or close all windows in this workspace before deleting it"
    }

    static func assignedRuleCount(_ config: WorkspaceConfiguration, in rules: [AppRule]) -> Int {
        rules.count { assignsRule($0, to: config) }
    }

    static func assignsRule(_ rule: AppRule, to config: WorkspaceConfiguration) -> Bool {
        rule.assignedWorkspaceName == config.name
    }
}

enum WorkspaceConfigurationAddPolicy {
    static func nextAvailableWorkspaceName(in configurations: [WorkspaceConfiguration]) -> String {
        WorkspaceIDPolicy.lowestUnusedRawID(in: configurations.map(\.name))
    }

    static func normalizedDisplayName(_ displayName: String?) -> String? {
        guard let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    static let addButtonHelp = "Add the lowest unused workspace ID"
    static let footerText =
        "Workspace IDs use positive numeric slots. Display Name stays editable. Workspaces 10+ start with unassigned direct hotkeys; add them here or through IPC/CLI."
}

struct WorkspacesSettingsTab: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    private let monitorProvider: @MainActor () -> [Monitor]

    @State private var editingConfig: WorkspaceConfiguration?
    @State private var isAddingNew = false
    @State private var pendingDeleteConfig: WorkspaceConfiguration?
    @State private var connectedMonitors: [Monitor] = []

    init(
        settings: SettingsStore,
        controller: WMController,
        monitorProvider: @escaping @MainActor () -> [Monitor] = { Monitor.current() }
    ) {
        self.settings = settings
        self.controller = controller
        self.monitorProvider = monitorProvider
    }

    var body: some View {
        Form {
            Section("Default Layout") {
                Picker("Layout Algorithm", selection: Bindable(settings.workspaces).defaultLayoutType) {
                    ForEach(LayoutType.allCases.filter { $0 != .defaultLayout }) { layout in
                        Text(layout.localizedDisplayName).tag(layout)
                    }
                }
                .settingsField(.generalDefaultLayoutType)
                .id("Layout Algorithm")
                .onChange(of: settings.workspaces.defaultLayoutType) { _, _ in
                    controller.updateWorkspaceConfig()
                }
            }
            .id("Default Layout")

            Section("Workspace Switching") {
                Toggle("Wrap Around", isOn: Bindable(settings.workspaces).switchWrapAround)
                    .id("Wrap Around")
                    .settingsField(.generalWorkspaceSwitchWrapAround)

                Toggle(
                    "Go Back When Switching to the Current Workspace",
                    isOn: Bindable(settings.workspaces).autoBackAndForth
                )
                .settingsField(.generalWorkspaceAutoBackAndForth)
                SettingsCaption(
                    "A workspace shortcut or command palette entry for the workspace you are on returns to the previous workspace instead. omniwmctl is not affected."
                )
            }

            Section("Reopened Apps") {
                Toggle(
                    "Restore Windows of Reopened Apps",
                    isOn: Bindable(settings.workspaces).restoreReopenedAppWindows
                )
                .id("Restore Windows of Reopened Apps")
                .settingsField(.generalRestoreReopenedAppWindows)
                SettingsCaption(
                    "When an app quits and opens again within two minutes, its windows go back to their workspace and Niri column width, even when an app rule names another workspace. After OmniWM or your Mac restarts, an app’s only window also comes back when its title changed."
                )
            }

            Section("Scratchpads") {
                Toggle("Hide Scratchpad When I Focus Another Window", isOn: $settings.scratchpadAutoHide)
                    .id("Hide Scratchpad When I Focus Another Window")
                    .settingsField(.scratchpadsAutoHide)
                SettingsCaption(
                    "The revealed scratchpad is parked when a window outside it takes focus, and that window keeps focus. Moving between the scratchpad’s own windows, hovering, scrolling and switching workspaces leave it open. An app that brings its own window forward also hides it."
                )
            }

            Section {
                if settings.workspaces.configurations.isEmpty {
                    Text("No workspaces configured")
                        .foregroundStyle(.secondary)
                        .italic()
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                } else {
                    let labels = MonitorSettingsTabModel.displayLabels(for: connectedMonitors)
                    ForEach(sortedConfigurations) { config in
                        let home = WorkspaceHomeSelection(config.monitorAssignment, monitors: connectedMonitors)
                        WorkspaceConfigurationRow(
                            configuration: config,
                            homeMonitorName: home.displayName(labels: labels),
                            canDelete: canDeleteConfiguration(config),
                            deleteHelp: deleteConfigurationHelp(config),
                            onEdit: { editingConfig = config },
                            onDelete: { pendingDeleteConfig = config }
                        )
                        .settingsField(.workspaces, row: config.id.uuidString)
                    }
                }
            } header: {
                HStack {
                    Text("Workspace Configurations")
                    Spacer()
                    Button(action: { isAddingNew = true }, label: {
                        Label("Add workspace", systemImage: "plus.circle")
                    })
                    .buttonStyle(.plain)
                    .settingsField(.workspaces)
                    .help(addButtonHelp)
                    .accessibilityLabel("Add workspace")
                }
            } footer: {
                Text(WorkspaceConfigurationAddPolicy.footerText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshConnectedMonitors)
        .onReceive(
            NotificationCenter.default
                .publisher(for: NSApplication.didChangeScreenParametersNotification)
        ) { _ in
            refreshConnectedMonitors()
        }
        .sheet(item: $editingConfig) { config in
            WorkspaceEditSheet(
                configuration: config,
                isNew: false,
                connectedMonitors: connectedMonitors,
                onSave: { updated in
                    updateConfiguration(updated)
                    editingConfig = nil
                },
                onCancel: { editingConfig = nil }
            )
        }
        .sheet(isPresented: $isAddingNew) {
            WorkspaceEditSheet(
                configuration: WorkspaceConfiguration(
                    name: WorkspaceConfigurationAddPolicy
                        .nextAvailableWorkspaceName(in: settings.workspaces.configurations),
                    monitorAssignment: .main
                ),
                isNew: true,
                connectedMonitors: connectedMonitors,
                onSave: { newConfig in
                    addConfiguration(newConfig)
                    isAddingNew = false
                },
                onCancel: { isAddingNew = false }
            )
        }
        .confirmationDialog(
            "Delete workspace?",
            isPresented: isConfirmingDelete,
            presenting: pendingDeleteConfig
        ) { config in
            Button("Delete Workspace", role: .destructive) {
                deleteConfiguration(config)
            }
            .id("Delete Workspace")
            Button("Cancel", role: .cancel) {}
                .id("Cancel")
        } message: { config in
            Text(deleteConfirmationMessage(for: config))
        }
    }

    private func refreshConnectedMonitors() {
        connectedMonitors = Monitor.sortedByPosition(monitorProvider())
    }

    private var sortedConfigurations: [WorkspaceConfiguration] {
        settings.workspaces.configurations.sorted { WorkspaceIDPolicy.sortsBefore($0.name, $1.name) }
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(
            get: { pendingDeleteConfig != nil },
            set: { isPresented in
                if !isPresented {
                    pendingDeleteConfig = nil
                }
            }
        )
    }

    private var addButtonHelp: String {
        WorkspaceConfigurationAddPolicy.addButtonHelp
    }

    private func deleteConfirmationMessage(for config: WorkspaceConfiguration) -> String {
        let matchingRuleCount = WorkspaceConfigurationDeletePolicy.assignedRuleCount(config, in: settings.appRules)
        guard matchingRuleCount > 0 else {
            return "Delete workspace \(config.effectiveDisplayName)?"
        }
        let ruleText = matchingRuleCount == 1
            ? "1 app rule"
            : "\(matchingRuleCount) app rules"
        return "Delete workspace \(config.effectiveDisplayName)? This also clears workspace assignments from \(ruleText)."
    }

    private func canDeleteConfiguration(_ config: WorkspaceConfiguration) -> Bool {
        WorkspaceConfigurationDeletePolicy.canDelete(
            config,
            settings: settings,
            workspaceManager: controller.workspaceManager
        )
    }

    private func deleteConfigurationHelp(_ config: WorkspaceConfiguration) -> String {
        WorkspaceConfigurationDeletePolicy.deleteHelp(
            config,
            settings: settings,
            workspaceManager: controller.workspaceManager
        )
    }

    private func addConfiguration(_ config: WorkspaceConfiguration) {
        var sanitized = config
        sanitized.displayName = WorkspaceConfigurationAddPolicy.normalizedDisplayName(sanitized.displayName)
        if let normalizedName = WorkspaceIDPolicy.normalizeRawID(sanitized.name),
           !settings.workspaces.configurations.contains(where: { $0.name == normalizedName })
        {
            sanitized.name = normalizedName
        } else {
            sanitized.name = WorkspaceConfigurationAddPolicy.nextAvailableWorkspaceName(
                in: settings.workspaces.configurations
            )
        }
        settings.workspaces.configurations.append(sanitized)
        settings.workspaces.configurations.sort { WorkspaceIDPolicy.sortsBefore($0.name, $1.name) }
        controller.updateWorkspaceConfig()
    }

    private func updateConfiguration(_ config: WorkspaceConfiguration) {
        var sanitized = config
        sanitized.displayName = WorkspaceConfigurationAddPolicy.normalizedDisplayName(sanitized.displayName)
        if let index = settings.workspaces.configurations.firstIndex(where: { $0.id == sanitized.id }) {
            settings.workspaces.configurations[index] = sanitized
            settings.workspaces.configurations.sort { WorkspaceIDPolicy.sortsBefore($0.name, $1.name) }
            controller.updateWorkspaceConfig()
        }
    }

    private func deleteConfiguration(_ config: WorkspaceConfiguration) {
        guard canDeleteConfiguration(config) else { return }
        settings.workspaces.configurations.removeAll { $0.id == config.id }
        var rules = settings.appRules
        for index in rules.indices where WorkspaceConfigurationDeletePolicy.assignsRule(rules[index], to: config) {
            rules[index].assignToWorkspace = nil
            rules[index].assignToWorkspaceForAllWindows = nil
        }
        settings.appRules = rules
        controller.updateWorkspaceConfig()
        controller.updateAppRules()
    }
}
