// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import ObjectiveC

enum MenuContent: Equatable, Sendable {
    case all
    case application
    case apple
}

@MainActor
final class MenuExtractor {
    private let boldFont = NSFontManager.shared.convert(
        NSFont.menuFont(ofSize: NSFont.systemFontSize), toHaveTrait: .boldFontMask
    )
    private let reader: MenuAXReader

    init(
        environment: MenuExtractorEnvironment = .live,
        submenuTimeout: TimeInterval = 0.25
    ) {
        reader = MenuAXReader(environment: environment, submenuTimeout: submenuTimeout)
    }

    func getMenuBar(for pid: pid_t) -> AXUIElement? {
        reader.readMenuBar(for: pid)
    }

    func buildMenu(from element: AXUIElement, target: AnyObject?, action: Selector?) -> [NSMenuItem] {
        (try? buildMenu(from: element, content: .all, target: target, action: action)) ?? []
    }

    func buildMenu(
        from element: AXUIElement,
        content: MenuContent,
        target: AnyObject?,
        action: Selector?
    ) throws -> [NSMenuItem] {
        try autoreleasepool {
            let snapshots = try content == .all
                ? reader.readAllMenuBarSnapshots(from: element)
                : reader.readMenuBarSnapshots(from: element, content: content)
            return buildMenuItems(
                from: snapshots,
                target: target,
                action: action,
                isSubmenu: content == .apple,
                restoresAlternates: content == .apple
            )
        }
    }

    func buildSubmenu(
        from element: AXUIElement,
        target: AnyObject?,
        action: Selector?,
        isAppleMenu: Bool = false
    ) throws -> [NSMenuItem] {
        try autoreleasepool {
            let snapshots = try reader.readSubmenuSnapshots(from: element)
            return buildMenuItems(
                from: snapshots,
                target: target,
                action: action,
                isSubmenu: true,
                restoresAlternates: isAppleMenu
            )
        }
    }

    private struct FlattenContext {
        let excludeAppleMenu: Bool
        let maxDepth: Int
        let maxItems: Int
        let deadline: MenuAXDeadline
        var visited: [AXUIElement] = []
        var items: [MenuItemModel] = []

        mutating func markVisited(_ element: AXUIElement) -> Bool {
            if visited.contains(where: { CFEqual($0, element) }) { return false }
            visited.append(element)
            return true
        }
    }

    func flattenMenuItems(
        from menuBar: AXUIElement,
        appName _: String? = nil,
        excludeAppleMenu: Bool = false,
        maxDepth: Int = MenuAXReader.flattenMaxDepth,
        maxItems: Int = MenuAXReader.flattenMaxItems,
        timeout: TimeInterval = MenuAXReader.flattenDefaultTimeout
    ) -> [MenuItemModel] {
        guard maxDepth >= 0, maxItems > 0 else { return [] }
        var context = FlattenContext(
            excludeAppleMenu: excludeAppleMenu,
            maxDepth: maxDepth,
            maxItems: maxItems,
            deadline: reader.makeDeadline(timeout: timeout)
        )
        flattenMenuItemsRecursive(
            from: menuBar,
            parentPath: [],
            depth: 0,
            context: &context
        )
        return context.items
    }

    private func flattenMenuItemsRecursive(
        from element: AXUIElement,
        parentPath: [String],
        depth: Int,
        context: inout FlattenContext
    ) {
        guard depth <= context.maxDepth,
              context.items.count < context.maxItems,
              !reader.isExpired(context.deadline),
              context.markVisited(element),
              let children = try? reader.readChildren(from: element, deadline: context.deadline)
        else { return }

        for child in children {
            guard context.items.count < context.maxItems,
                  !reader.isExpired(context.deadline)
            else { return }
            flattenMenuItemChild(child, parentPath: parentPath, depth: depth, context: &context)
        }
    }

    private func flattenMenuItemChild(
        _ child: AXUIElement,
        parentPath: [String],
        depth: Int,
        context: inout FlattenContext
    ) {
        autoreleasepool {
            guard let itemData = try? reader.readItemAttributes(from: child, deadline: context.deadline),
                  let role = itemData["AXRole"] as? String, role != "AXSeparator",
                  let title = itemData["AXTitle"] as? String, !title.isEmpty,
                  itemData["AXEnabled"] as? Bool == true
            else { return }
            if context.excludeAppleMenu, depth == 0, MenuAXReader.isAppleMenuItem(itemData) { return }

            let submenuRoot: AXUIElement?
            do {
                submenuRoot = try reader.readSubmenuRootLenient(from: itemData, deadline: context.deadline)
            } catch {
                return
            }
            if let submenuRoot {
                guard depth < context.maxDepth else { return }
                flattenMenuItemsRecursive(
                    from: submenuRoot,
                    parentPath: parentPath + [title],
                    depth: depth + 1,
                    context: &context
                )
            } else if role != "AXMenuBarItem" {
                var shortcut: String?
                if let cmd = itemData["AXMenuItemCmdChar"] as? String, !cmd.isEmpty {
                    let flags = NSEvent.ModifierFlags.fromAXModifiers(itemData["AXMenuItemCmdModifiers"] as? Int)
                    shortcut = formatKeyboardShortcut(cmd, modifiers: flags)
                }
                let fullPath = (parentPath + [title]).joined(separator: " > ")
                context.items.append(MenuItemModel(
                    title: title,
                    fullPath: fullPath,
                    keyboardShortcut: shortcut,
                    axElement: child,
                    parentTitles: parentPath
                ))
            }
        }
    }

    private func formatKeyboardShortcut(_ key: String, modifiers: NSEvent.ModifierFlags) -> String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        parts.append(key.uppercased())
        return parts.joined()
    }

    func buildMenuItems(
        from snapshots: [MenuItemSnapshot],
        target: AnyObject?,
        action: Selector?,
        isSubmenu: Bool,
        restoresAlternates: Bool = false
    ) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        items.reserveCapacity(snapshots.count)

        var appleItem: NSMenuItem?
        var isFirst = true
        var needsSeparator = false

        for (index, snapshot) in snapshots.enumerated() {
            autoreleasepool {
                let isApple = !isSubmenu && MenuAXReader.isAppleMenuItem(snapshot.attributes)
                let item = buildSingleMenuItem(
                    from: snapshot,
                    target: target,
                    action: action,
                    isAppleMenu: isApple
                )
                if item.isSeparatorItem {
                    needsSeparator = true
                    return
                }

                if !isSubmenu, isFirst || isApple {
                    item.attributedTitle = NSAttributedString(
                        string: item.title,
                        attributes: [.font: boldFont]
                    )
                    if !isApple {
                        isFirst = false
                    }
                }

                if needsSeparator, !items.isEmpty {
                    items.append(.separator())
                    needsSeparator = false
                }

                if isApple {
                    appleItem = item
                    return
                }
                if restoresAlternates, index > 0, let primary = items.last {
                    Self.restoreAlternate(
                        item, from: snapshot, after: primary, primarySnapshot: snapshots[index - 1]
                    )
                }
                items.append(item)
            }
        }

        if let apple = appleItem {
            if !items.isEmpty, !(items.last?.isSeparatorItem ?? true) {
                items.append(.separator())
            }
            items.append(apple)
        }

        return items
    }

    private static func restoreAlternate(
        _ item: NSMenuItem,
        from snapshot: MenuItemSnapshot,
        after primary: NSMenuItem,
        primarySnapshot: MenuItemSnapshot
    ) {
        let modifierKey = kAXMenuItemCmdModifiersAttribute as String
        guard !primary.isSeparatorItem, primary.submenu == nil, item.submenu == nil,
              primary.keyEquivalent == item.keyEquivalent,
              let modifiers = snapshot.attributes[modifierKey] as? Int
        else { return }

        let ignoredModifiers: NSEvent.ModifierFlags = item.keyEquivalent.isEmpty ? .command : []
        let primaryMask = NSEvent.ModifierFlags.fromAXModifiers(primarySnapshot.attributes[modifierKey] as? Int)
            .subtracting(ignoredModifiers)
        let alternateMask = NSEvent.ModifierFlags.fromAXModifiers(modifiers).subtracting(ignoredModifiers)
        guard alternateMask.isStrictSuperset(of: primaryMask) else { return }

        primary.keyEquivalentModifierMask = primaryMask
        item.keyEquivalentModifierMask = alternateMask
        item.isAlternate = true
    }

    private func buildSingleMenuItem(
        from snapshot: MenuItemSnapshot,
        target: AnyObject?,
        action: Selector?,
        isAppleMenu: Bool
    ) -> NSMenuItem {
        let itemData = snapshot.attributes
        let title = itemData["AXTitle"] as? String ?? ""
        let role = itemData["AXRole"] as? String ?? ""

        if title.isEmpty || role == "AXSeparator" {
            return .separator()
        }

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = snapshot.element
        if let identifier = itemData["AXIdentifier"] as? String, !identifier.isEmpty {
            item.identifier = NSUserInterfaceItemIdentifier(identifier)
        }

        item.isEnabled = itemData["AXEnabled"] as? Bool ?? false

        if let mark = itemData["AXMenuItemMarkChar"] as? String, !mark.isEmpty {
            item.state = mark == "✓" ? .on : (mark == "•" ? .mixed : .off)
        }

        setKeyboardShortcut(for: item, from: itemData)

        if let root = snapshot.submenuRoot {
            let submenu = NSMenu(title: item.title)
            submenu.autoenablesItems = false
            submenu.delegate = target as? NSMenuDelegate
            submenu.axRootElement = root
            if isAppleMenu {
                submenu.identifier = NSMenu.appleSubmenuIdentifier
            }
            item.submenu = submenu
        } else if item.isEnabled {
            item.target = target
            item.action = action
        }

        return item
    }

    private func setKeyboardShortcut(for item: NSMenuItem, from values: [String: Any]) {
        guard let cmd = values["AXMenuItemCmdChar"] as? String, !cmd.isEmpty else { return }

        item.keyEquivalent = cmd.lowercased()
        let flags = NSEvent.ModifierFlags.fromAXModifiers(values["AXMenuItemCmdModifiers"] as? Int)
        item.keyEquivalentModifierMask = flags
    }
}

@MainActor private var kAXRootElementAssociatedKey: UInt8 = 0

@MainActor
extension NSMenu {
    static let appleSubmenuIdentifier = NSUserInterfaceItemIdentifier(rawValue: "com.omniwm.menu.appleSubmenu")

    var axRootElement: AXUIElement? {
        get {
            guard let value = objc_getAssociatedObject(self, &kAXRootElementAssociatedKey) else {
                return nil
            }
            return AXUIElement.from(value as CFTypeRef)
        }
        set {
            objc_setAssociatedObject(
                self, &kAXRootElementAssociatedKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }
}

extension NSEvent.ModifierFlags {
    static func fromAXModifiers(_ maybeMods: Int?) -> NSEvent.ModifierFlags {
        let modifiers = AXMenuItemModifiers(rawValue: UInt32(truncatingIfNeeded: maybeMods ?? 0))
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if !modifiers.contains(.noCommand) { flags.insert(.command) }
        return flags
    }
}
