// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@preconcurrency import AppKit
@preconcurrency import ApplicationServices

extension MenuAnywhereController {
    func cleanupMenuItems(_ items: [NSMenuItem]) {
        for item in items {
            if let submenu = item.submenu {
                cleanupMenuItems(submenu.items)
                submenu.removeAllItems()
                submenu.delegate = nil
                submenu.axRootElement = nil
                item.submenu = nil
            }
            item.representedObject = nil
            item.target = nil
            item.action = nil
        }
    }

    @objc func menuAction(_ sender: NSMenuItem) {
        guard let representedObject = sender.representedObject,
              let element = AXUIElement.from(representedObject as CFTypeRef),
              let (app, content) = currentSource, !app.isTerminated
        else { return }

        cancelDeferredMenuAction()
        let canRetry = { app.isActive && !app.isTerminated }
        if app.isActive {
            pressMenuItem(
                element, selection: Self.uniqueSelection(of: sender), pid: app.processIdentifier,
                content: content, canRetry: canRetry
            ) { performPress($0, "performPressFailed") }
        } else {
            let selection = Self.uniqueSelection(of: sender, allowMissingIdentifier: true)
            let delay = activationDelay
            app.activate(options: [])
            deferredMenuActionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, !app.isTerminated else { return }
                pressMenuItem(
                    element, selection: selection, pid: app.processIdentifier,
                    content: content, canRetry: canRetry
                ) { self.performPress($0, "performPressFailed") }
            }
        }
    }

    static func uniqueSelection(of item: NSMenuItem, allowMissingIdentifier: Bool = false) -> Selection? {
        guard allowMissingIdentifier || item.identifier != nil else { return nil }
        var path: [String] = []
        for step in sequence(first: item, next: { $0.parent }) {
            let title = step.title
            guard let menu = step.menu, !title.isEmpty,
                  !menu.items.contains(where: { $0 !== step && $0.title == title })
            else { return nil }
            path.append(title)
        }
        path.reverse()
        return (path, item.identifier)
    }

    func pressMenuItem(
        _ element: AXUIElement, selection: @autoclosure () -> Selection?, pid: pid_t,
        content: MenuContent = .all,
        canRetry: () -> Bool,
        press: (AXUIElement) -> AXError
    ) {
        guard press(element) == .invalidUIElement, canRetry(), let selection = selection(),
              !selection.path.isEmpty else { return }
        var level = menuLoader(pid, content, nil, nil)
        for (index, title) in selection.path.enumerated() {
            guard case let .loaded(items) = level else { return }
            var match: NSMenuItem?
            for candidate in items where candidate.title == title {
                guard match == nil else { return }
                match = candidate
            }
            guard let item = match, item.isEnabled, !item.isHidden else { return }
            if index == selection.path.count - 1 {
                guard item.submenu == nil, item.identifier == selection.identifier,
                      let value = item.representedObject,
                      let fresh = AXUIElement.from(value as CFTypeRef), !CFEqual(fresh, element), canRetry()
                else { return }
                _ = press(fresh)
                return
            }
            guard let menu = item.submenu, let root = menu.axRootElement else { return }
            level = submenuLoader(root, nil, nil, menu.identifier == NSMenu.appleSubmenuIdentifier)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === activeMenu { return }
        menu.autoenablesItems = false
        if let (app, _) = currentSource, app.isTerminated { return }
        guard menu.items.isEmpty, let root = menu.axRootElement else { return }

        let isAppleMenu = menu.identifier == NSMenu.appleSubmenuIdentifier
        populate(menu, with: submenuLoader(root, self, #selector(menuAction(_:)), isAppleMenu))
    }

    func populate(_ menu: NSMenu, with result: MenuSubmenuLoadResult) {
        switch result {
        case let .loaded(items) where !items.isEmpty:
            items.forEach(menu.addItem)
        case .loaded:
            menu.addItem(statusItem(title: "(No items)"))
        case .unavailable:
            menu.addItem(statusItem(title: "(Unavailable)"))
        }
    }

    private func statusItem(title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
