// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class WorkspaceBarMenuPresenter: NSObject {
    static let menuIconSize = NSSize(width: 16, height: 16)

    private var selections: [WorkspaceBarMenuSelection] = []
    private var selectedItem: WorkspaceBarMenuSelection?
    private var activeMenu: NSMenu?
    private var revision = 0

    var isTracking: Bool {
        activeMenu != nil
    }

    func present(
        _ items: [WorkspaceBarMenuItem],
        at location: CGPoint,
        in view: NSView
    ) -> WorkspaceBarMenuSelection? {
        guard activeMenu == nil, !items.isEmpty else { return nil }
        let request = revision
        selectedItem = nil
        let menu = makeMenu(items)
        activeMenu = menu
        defer {
            activeMenu = nil
            selectedItem = nil
            selections.removeAll(keepingCapacity: true)
        }
        menu.popUp(positioning: nil, at: location, in: view)
        return request == revision ? selectedItem : nil
    }

    func cancel() {
        revision &+= 1
        selectedItem = nil
        activeMenu?.cancelTracking()
    }

    func makeMenu(_ items: [WorkspaceBarMenuItem]) -> NSMenu {
        selections.removeAll(keepingCapacity: true)
        return buildMenu(items)
    }

    func selection(for menuItem: NSMenuItem) -> WorkspaceBarMenuSelection? {
        guard menuItem.isEnabled, selections.indices.contains(menuItem.tag) else { return nil }
        return selections[menuItem.tag]
    }

    private func buildMenu(_ items: [WorkspaceBarMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            menu.addItem(makeItem(item))
        }
        return menu
    }

    private func makeItem(_ item: WorkspaceBarMenuItem) -> NSMenuItem {
        switch item {
        case let .action(title, action, isEnabled, isChecked, icon):
            return makeSelectableItem(
                title: title,
                selection: .action(action),
                isEnabled: isEnabled,
                isChecked: isChecked,
                icon: icon
            )
        case let .focusWindow(title, token, isEnabled, isChecked, icon):
            return makeSelectableItem(
                title: title,
                selection: .focusWindow(token),
                isEnabled: isEnabled,
                isChecked: isChecked,
                icon: icon
            )
        case let .submenu(title, children, isEnabled, icon):
            let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            menuItem.submenu = buildMenu(children)
            menuItem.isEnabled = isEnabled && !children.isEmpty
            menuItem.image = icon.map { Self.sizedMenuIcon($0.image) }
            return menuItem
        case let .header(title):
            return NSMenuItem.sectionHeader(title: title)
        case .separator:
            return NSMenuItem.separator()
        }
    }

    private func makeSelectableItem(
        title: String,
        selection: WorkspaceBarMenuSelection,
        isEnabled: Bool,
        isChecked: Bool,
        icon: WorkspaceBarMenuIcon?
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: #selector(select(_:)), keyEquivalent: "")
        menuItem.target = self
        menuItem.tag = selections.count
        menuItem.isEnabled = isEnabled
        menuItem.state = isChecked ? .on : .off
        menuItem.image = icon.map { Self.sizedMenuIcon($0.image) }
        selections.append(selection)
        return menuItem
    }

    static func sizedMenuIcon(_ source: NSImage) -> NSImage {
        let resized = source.copy() as? NSImage ?? source
        resized.size = menuIconSize
        return resized
    }

    @objc private func select(_ sender: NSMenuItem) {
        selectedItem = selection(for: sender)
    }
}
