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

    private(set) var statusItem: NSStatusItem?
    private let perform: @MainActor (HotkeyCommand) -> Void

    var title: String {
        statusItem?.button?.title ?? ""
    }

    init(perform: @escaping @MainActor (HotkeyCommand) -> Void) {
        self.perform = perform
        super.init()
    }

    func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        StatusItemPersistence.configureOptionalItem(item, as: .focusedApp)
        item.menu = makeMenu()
        statusItem = item
        update(appName: nil)
    }

    func remove() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    func update(appName: String?) {
        guard let button = statusItem?.button else { return }
        if let appName, !appName.isEmpty {
            button.title = StatusBarController.truncatedStatusBarAppName(appName)
            button.image = nil
            button.imagePosition = .noImage
            button.toolTip = appName
        } else {
            button.title = ""
            button.image = NSImage(
                systemSymbolName: "macwindow",
                accessibilityDescription: String(localized: "Focused app")
            )
            button.imagePosition = .imageOnly
            button.toolTip = String(localized: "No focused app")
        }
        button.setAccessibilityLabel(String(localized: "Focused app"))
        button.setAccessibilityValue(appName ?? "")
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
