// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct MouseTrackpadSettingsTab: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @State private var missionControlGestureProbe: MissionControlGestureProbe
    @State private var gestureEditor: GestureAssignmentEditor
    @Environment(SettingsNavigationModel.self) private var navigation
    @State private var connectedMonitors: [Monitor] = Monitor.current()

    init(
        settings: SettingsStore,
        controller: WMController,
        missionControlGestureProbe: MissionControlGestureProbe = MissionControlGestureProbe(),
        gestureEditor: GestureAssignmentEditor = GestureAssignmentEditor()
    ) {
        self.settings = settings
        self.controller = controller
        _missionControlGestureProbe = State(initialValue: missionControlGestureProbe)
        _gestureEditor = State(initialValue: gestureEditor)
    }

    var body: some View {
        SettingsTabs(
            selection: Binding(get: { navigation.route.tab ?? "trackpad" }, set: { navigation.selectTab($0) }),
            tabs: [("Trackpad", "trackpad"), ("Mouse & Focus", "mouse")]
        ) { tab in
            if tab == "mouse" {
                Form {
                    mouseMoveAndResizeSection
                    focusFollowsMouseSection
                }
                .formStyle(.grouped)
            } else {
                Form {
                    TrackpadGesturesSettingsPanel(
                        settings: settings,
                        monitors: connectedMonitors,
                        editor: gestureEditor
                    )
                    macOSGestureSection
                }
                .formStyle(.grouped)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .onAppear(perform: missionControlGestureProbe.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            missionControlGestureProbe.refresh()
        }
        .onReceive(NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification))
        { _ in
            connectedMonitors = Monitor.current()
        }
    }

    private var macOSGestureSection: some View {
        Section("macOS Gestures") {
            SettingsCaption(
                localized: "macOS can also respond to the same fingers. Turn off matching gestures in System Settings → Trackpad → More Gestures if both actions fire."
            )
            if missionControlMayInterceptGestures {
                Label(
                    "Mission Control is enabled and may intercept matching upward swipes.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Button("Open Trackpad Settings", action: missionControlGestureProbe.openTrackpadSettings)
                .id("Open Trackpad Settings")
                .accessibilityHint("Opens macOS Trackpad settings. Select More Gestures to review system gestures.")
        }
        .id("macOS Gestures")
    }

    private var missionControlMayInterceptGestures: Bool {
        missionControlGestureProbe.mayInterceptGestures(settings.gestures)
    }

    private var mouseMoveAndResizeSection: some View {
        Section("Mouse Move & Resize") {
            Picker(
                "Dwindle Group Across Displays",
                selection: Bindable(settings.gestures).dwindleGroupDragAcrossDisplays
            ) {
                ForEach(DwindleGroupDrag.allCases) { mode in
                    Text(mode.localizedDisplayName).tag(mode)
                }
            }
            .id("Dwindle Group Across Displays")

            SettingsCaption(
                localized: "Choose what dragging a Dwindle group by its title bar moves onto another display. A whole group moved into Niri becomes one tabbed column. Dragging an individual group tab moves only that tab."
            )

            Stepper(
                value: Bindable(settings.gestures).dragEdgeScrollDelayMs,
                in: GestureSettings.dragEdgeScrollDelayRange,
                step: 50
            ) {
                Text("Drag edge scroll delay: \(settings.gestures.dragEdgeScrollDelayMs) ms")
            }
            .id("Drag edge scroll delay")
            Toggle("Fixed drag edge zone width", isOn: Binding(
                get: { settings.gestures.dragEdgeZoneWidth != nil },
                set: { settings.gestures.dragEdgeZoneWidth = $0 ? 48 : nil }
            ))
            .id("Fixed drag edge zone width")
            if let width = settings.gestures.dragEdgeZoneWidth {
                Stepper(
                    value: Binding(
                        get: { width },
                        set: { settings.gestures.dragEdgeZoneWidth = $0 }
                    ),
                    in: GestureSettings.dragEdgeZoneWidthRange,
                    step: 4
                ) {
                    Text("Edge zone width: \(Int(width)) pt")
                }
            }
            SettingsCaption(
                localized: "Dragging a window into the edge zone scrolls the Niri view after the delay. The width is automatic by default, 3 percent of the display with a 40 point minimum."
            )
        }
        .id("Mouse Move & Resize")
    }

    private var focusFollowsMouseSection: some View {
        Section("Focus Follows Mouse") {
            Toggle("Enable Focus Follows Mouse", isOn: Bindable(settings.focus).followsMouse)
                .id("Enable Focus Follows Mouse")
                .onChange(of: settings.focus.followsMouse) { _, newValue in
                    controller.setFocusFollowsMouse(newValue)
                }

            Toggle("Raise Window When Focus Follows Mouse", isOn: Bindable(settings.focus).raiseOnMouseFocus)
                .id("Raise Window When Focus Follows Mouse")
                .disabled(!settings.focus.followsMouse)

            Toggle("Only Focus Fully Visible Niri Windows", isOn: Bindable(settings.focus).followsMouseOnlyFullyVisible)
                .id("Only Focus Fully Visible Niri Windows")
                .disabled(!settings.focus.followsMouse)

            SettingsCaption(
                localized: "Ignore partially offscreen Niri windows and disable hover navigation at screen edges. Click or use the keyboard to reveal them."
            )

            SettingsSliderRow(
                label: String(localized: "Edge navigation interval"),
                value: Bindable(settings.focus).edgeNavigationInterval,
                range: FocusSettings.edgeNavigationIntervalRange,
                step: FocusSettings.edgeNavigationIntervalStep,
                valueText: String(
                    localized: "\(settings.focus.edgeNavigationInterval.formatted(.number.precision(.fractionLength(0 ... 2))))s"
                )
            )
            .id("Edge navigation interval")
            .disabled(!settings.focus.followsMouse || settings.focus.followsMouseOnlyFullyVisible)

            SettingsCaption(
                localized: "Hover at a Niri screen edge to move one column after this interval, then repeat while the pointer stays on the edge or preview. Move away to stop."
            )

            Picker("Focus Lock Modifier", selection: Bindable(settings.focus).lockModifier) {
                ForEach(FocusLockModifier.allCases, id: \.self) { key in
                    Text(key.localizedDisplayName).tag(key)
                }
            }
            .id("Focus Lock Modifier")
            .disabled(!settings.focus.followsMouse)

            SettingsCaption(
                localized: "Hold this modifier to move the cursor over other windows without changing focus."
            )
        }
        .id("Focus Follows Mouse")
    }
}
