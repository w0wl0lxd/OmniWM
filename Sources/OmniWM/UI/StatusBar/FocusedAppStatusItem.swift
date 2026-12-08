// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

// A second, native menu bar item that shows the focused app. It has its own autosave name, so Thaw
// and System Settings > Menu Bar list, order and hide it apart from the main OmniWM item.
@MainActor
final class FocusedAppStatusItem: NSObject {
    static let menuCommands: [HotkeyCommand] = [
        .focus(.left),
        .focus(.right),
        .focus(.up),
        .focus(.down),
        .focusNavigation(.previous),
        .toggleFloatingFocus
    ]

    private static let placeholderImage = NSImage(
        systemSymbolName: "macwindow",
        accessibilityDescription: String(localized: "Focused app")
    )

    private(set) var statusItem: NSStatusItem?
    private var autosaveName = StatusItemPersistence.OwnedItem.focusedApp.autosaveName
    private var hasRenderedAppName = false
    private var lastRenderedAppName: String?
    private let perform: @MainActor (HotkeyCommand) -> Void

    var title: String {
        statusItem?.button?.title ?? ""
    }

    init(perform: @escaping @MainActor (HotkeyCommand) -> Void) {
        self.perform = perform
        super.init()
    }

    // Tests pass their own autosave name so they never write the user's real item preferences.
    func install(autosaveName: String = StatusItemPersistence.OwnedItem.focusedApp.autosaveName) {
        guard statusItem == nil else { return }
        self.autosaveName = autosaveName
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        StatusItemPersistence.configureOptionalItem(item, autosaveName: autosaveName)
        item.menu = makeMenu()
        statusItem = item
        hasRenderedAppName = false
        lastRenderedAppName = nil
        update(appName: nil)
    }

    // Turning the setting off resets a stored hidden state, because AppKit can keep one after
    // the removal and the next install would then show no item. Quitting keeps the user's choice.
    func remove(resettingStoredVisibility defaults: UserDefaults? = nil) {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
        hasRenderedAppName = false
        lastRenderedAppName = nil
        if let defaults {
            StatusItemPersistence.clearVisibilityPreferences(autosaveName: autosaveName, defaults: defaults)
        }
    }

    func update(appName: String?) {
        guard let button = statusItem?.button else { return }
        let normalized = appName.flatMap { $0.isEmpty ? nil : $0 }
        if hasRenderedAppName, normalized == lastRenderedAppName {
            return
        }
        hasRenderedAppName = true
        lastRenderedAppName = normalized
        if let normalized {
            button.title = StatusBarController.truncatedStatusBarAppName(normalized)
            button.image = nil
            button.imagePosition = .noImage
            button.toolTip = normalized
        } else {
            button.title = ""
            button.image = Self.placeholderImage
            button.imagePosition = .imageOnly
            button.toolTip = String(localized: "No focused app")
        }
        button.setAccessibilityLabel(String(localized: "Focused app"))
        button.setAccessibilityValue(normalized ?? "")
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for command in Self.menuCommands {
            let item = NSMenuItem(
                title: command.localizedDisplayName,
                action: #selector(runCommand(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = command
            menu.addItem(item)
        }
        return menu
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? HotkeyCommand else { return }
        perform(command)
    }
}
