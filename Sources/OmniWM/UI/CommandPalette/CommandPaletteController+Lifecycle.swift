// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension CommandPaletteController {
    func installEventMonitor() {
        removeEventMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.localEvents) { [weak self] event in
            guard let self, isVisible else { return event }
            return consumesLocalEvent(event) ? nil : event
        }
    }

    func handlesLocalKey(_ event: NSEvent) -> Bool {
        !isConfirmingClipboardClear && !isPresentingModalPrompt && !nativeMenu.isTracking
            && ((launcherQuickLook == nil && shellDesktopFocus == nil) || event.window === presentation.panel)
    }

    func removeEventMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    func restoreKeyWindowAfterModalPrompt() {
        if isVisible, let panel = presentation.panel { takeKeyboard(panel) }
    }

    func takeKeyboard(_ window: NSWindow) {
        keyboardTakenAt = ProcessInfo.processInfo.systemUptime
        window.makeKey()
    }

    func windowDidChangeBackingProperties(_: Notification) {
        guard let panel = presentation.panel else { return }
        presentation.backingPropertiesChanged(panel)
        if isVisible { publishShellData() }
    }

    func windowDidResize(_: Notification) {
        guard isVisible, let panel = presentation.panel else { return }
        presentation.liveResized(panel, expanded: isExpanded)
        publishShellData()
    }

    func windowDidResignKey(_: Notification) {
        guard isVisible, !isProgrammaticDismiss, !isConfirmingClipboardClear, !isPresentingModalPrompt,
              !nativeMenu.isTracking, launcherQuickLook == nil, shellDesktopFocus == nil
        else {
            return
        }
        dismiss(reason: .deactivation)
    }
}
