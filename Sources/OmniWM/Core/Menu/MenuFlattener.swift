// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices

// Walks a menu tree into a flat list for Menu Anywhere. Every AX read goes through the
// extractor environment with the smaller of the per-call timeout and the time left on one
// shared deadline, so a stuck app cannot hold the main thread past that deadline. When the
// deadline passes, the walk stops and `items` keeps what it read.
@MainActor
final class MenuFlattener {
    private enum Visit {
        case proceed
        case deadlineExceeded
    }

    private enum Submenu {
        case none
        case root(AXUIElement)
        case deadlineExceeded
    }

    private let environment: MenuExtractorEnvironment
    private let submenuTimeout: TimeInterval
    private let excludeAppleMenu: Bool
    private let deadline: MenuAXDeadline
    private(set) var items: [MenuItemModel] = []

    init(
        environment: MenuExtractorEnvironment,
        submenuTimeout: TimeInterval,
        flattenTimeout: TimeInterval,
        excludeAppleMenu: Bool
    ) {
        self.environment = environment
        self.submenuTimeout = submenuTimeout
        self.excludeAppleMenu = excludeAppleMenu
        deadline = MenuAXDeadline(start: environment.now(), timeout: flattenTimeout)
    }

    // Returns false when the deadline stopped the walk.
    func walk(_ element: AXUIElement, parentPath: [String], depth: Int) -> Bool {
        guard let timeout = callTimeout() else { return false }
        guard let children = readChildren(of: element, timeout: timeout) else { return true }
        for child in children {
            var outcome = Visit.proceed
            autoreleasepool { outcome = self.visit(child, parentPath: parentPath, depth: depth) }
            if outcome == .deadlineExceeded { return false }
        }
        return true
    }

    private func visit(_ child: AXUIElement, parentPath: [String], depth: Int) -> Visit {
        guard let timeout = callTimeout() else { return .deadlineExceeded }
        guard let itemData = readAttributes(of: child, timeout: timeout) else { return .proceed }

        let title = itemData["AXTitle"] as? String ?? ""
        let role = itemData["AXRole"] as? String ?? ""
        if title.isEmpty || role == "AXSeparator" { return .proceed }

        switch submenuRoot(of: itemData) {
        case .deadlineExceeded:
            return .deadlineExceeded
        case let .root(root):
            if excludeAppleMenu, depth == 0, MenuAXReader.isAppleMenuItem(itemData) { return .proceed }
            let completed = walk(root, parentPath: parentPath + [title], depth: depth + 1)
            return completed ? .proceed : .deadlineExceeded
        case .none:
            if itemData["AXEnabled"] as? Bool ?? true {
                items.append(makeItem(title: title, data: itemData, element: child, parentPath: parentPath))
            }
            return .proceed
        }
    }

    private func makeItem(
        title: String,
        data: [String: Any],
        element: AXUIElement,
        parentPath: [String]
    ) -> MenuItemModel {
        var shortcut: String?
        if let cmd = data["AXMenuItemCmdChar"] as? String, !cmd.isEmpty {
            let flags = NSEvent.ModifierFlags.fromAXModifiers(data["AXMenuItemCmdModifiers"] as? Int)
            shortcut = MenuExtractor.formatKeyboardShortcut(cmd, modifiers: flags)
        }
        return MenuItemModel(
            title: title,
            fullPath: (parentPath + [title]).joined(separator: " > "),
            keyboardShortcut: shortcut,
            axElement: element,
            parentTitles: parentPath
        )
    }

    private func submenuRoot(of itemData: [String: Any]) -> Submenu {
        guard let first = (itemData["AXChildren"] as? [AXUIElement])?.first else { return .none }
        guard let timeout = callTimeout() else { return .deadlineExceeded }
        let role = try? environment.readAttribute(first, kAXRoleAttribute as CFString, timeout)
        return role as? String == "AXMenu" ? .root(first) : .none
    }

    private func callTimeout() -> Float? {
        guard let remaining = try? deadline.remaining(at: environment.now()) else { return nil }
        return min(remaining, Float(submenuTimeout))
    }

    private func readChildren(of element: AXUIElement, timeout: Float) -> [AXUIElement]? {
        guard let value = try? environment.readAttribute(element, kAXChildrenAttribute as CFString, timeout),
              let children = value as? [AXUIElement], !children.isEmpty
        else { return nil }
        return children
    }

    private func readAttributes(of element: AXUIElement, timeout: Float) -> [String: Any]? {
        let names = MenuAXReader.itemAttributeKeys
        guard let values = try? environment.readAttributes(element, names as CFArray, timeout),
              let decoded = try? MenuAXReader.decodeAttributeValues(names: names, values: values),
              !decoded.isEmpty
        else { return nil }
        return decoded
    }
}
