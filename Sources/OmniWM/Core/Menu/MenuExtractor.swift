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
    static let defaultFlattenTimeout: TimeInterval = 0.75
    static let defaultMaxFlattenDepth = 8

    private let boldFont = NSFontManager.shared.convert(
        NSFont.menuFont(ofSize: NSFont.systemFontSize), toHaveTrait: .boldFontMask
    )
    private let reader: MenuAXReader
    private let flattenTimeout: TimeInterval
    private let maxFlattenDepth: Int

    init(
        environment: MenuExtractorEnvironment = .live,
        submenuTimeout: TimeInterval = 0.25,
        flattenTimeout: TimeInterval = defaultFlattenTimeout,
        maxFlattenDepth: Int = defaultMaxFlattenDepth
    ) {
        reader = MenuAXReader(environment: environment, submenuTimeout: submenuTimeout)
        self.flattenTimeout = flattenTimeout
        self.maxFlattenDepth = maxFlattenDepth
    }

    func getMenuBar(for pid: pid_t) -> AXUIElement? {
        try? reader.readMenuBar(for: pid)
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
            let snapshots = try reader.readMenuBarSnapshots(from: element, content: content)
            return buildMenuItems(
                from: snapshots,
                target: target,
                action: action,
                isSubmenu: content == .apple
            )
        }
    }

    func buildSubmenu(
        from element: AXUIElement,
        target: AnyObject?,
        action: Selector?
    ) throws -> [NSMenuItem] {
        try autoreleasepool {
            let snapshots = try reader.readSubmenuSnapshots(from: element)
            return makeSubmenuItems(from: snapshots, target: target, action: action)
        }
    }

    func makeSubmenuItems(
        from snapshots: [MenuItemSnapshot],
        target: AnyObject?,
        action: Selector?
    ) -> [NSMenuItem] {
        buildMenuItems(from: snapshots, target: target, action: action, isSubmenu: true)
    }

    private struct FlattenContext {
        let excludeAppleMenu: Bool
        let deadline: MenuAXDeadline
    }

    func flattenMenuItems(
        from menuBar: AXUIElement,
        appName _: String? = nil,
        excludeAppleMenu: Bool = false
    ) -> [MenuItemModel] {
        let context = FlattenContext(
            excludeAppleMenu: excludeAppleMenu,
            deadline: reader.makeDeadline(timeout: flattenTimeout)
        )
        var items: [MenuItemModel] = []
        do {
            try flattenMenuItemsRecursive(
                from: menuBar,
                parentPath: [],
                depth: 0,
                context: context,
                into: &items
            )
        } catch {
            return items
        }
        return items
    }

    private func flattenMenuItemsRecursive(
        from element: AXUIElement,
        parentPath: [String],
        depth: Int,
        context: FlattenContext,
        into items: inout [MenuItemModel]
    ) throws {
        guard depth <= maxFlattenDepth else { return }

        let (snapshots, timedOut) = try reader.readFlattenedSnapshots(
            from: element,
            deadline: context.deadline,
            excludeAppleMenu: context.excludeAppleMenu && depth == 0
        )

        for snapshot in snapshots {
            try autoreleasepool {
                try appendFlattenedSnapshot(
                    snapshot,
                    parentPath: parentPath,
                    depth: depth,
                    context: context,
                    allowSubmenuRecursion: !timedOut,
                    into: &items
                )
            }
        }

        if timedOut {
            throw MenuExtractionError.deadlineExceeded
        }
    }

    private func appendFlattenedSnapshot(
        _ snapshot: MenuItemSnapshot,
        parentPath: [String],
        depth: Int,
        context: FlattenContext,
        allowSubmenuRecursion: Bool,
        into items: inout [MenuItemModel]
    ) throws {
        let itemData = snapshot.attributes
        let title = itemData["AXTitle"] as? String ?? ""
        let role = itemData["AXRole"] as? String ?? ""
        guard !title.isEmpty, role != "AXSeparator" else { return }

        if let submenuRoot = snapshot.submenuRoot {
            guard allowSubmenuRecursion, depth < maxFlattenDepth else { return }
            do {
                try flattenMenuItemsRecursive(
                    from: submenuRoot,
                    parentPath: parentPath + [title],
                    depth: depth + 1,
                    context: context,
                    into: &items
                )
            } catch MenuExtractionError.deadlineExceeded {
                throw MenuExtractionError.deadlineExceeded
            } catch {
                return
            }
        } else if depth > 0, role != "AXMenuBarItem" {
            items.append(makeFlattenedLeafItem(from: snapshot, title: title, parentPath: parentPath))
        }
    }

    private func makeFlattenedLeafItem(
        from snapshot: MenuItemSnapshot,
        title: String,
        parentPath: [String]
    ) -> MenuItemModel {
        let itemData = snapshot.attributes
        var shortcut: String?
        if let cmd = itemData["AXMenuItemCmdChar"] as? String, !cmd.isEmpty {
            let flags = NSEvent.ModifierFlags.fromAXModifiers(
                itemData["AXMenuItemCmdModifiers"] as? Int
            )
            shortcut = formatKeyboardShortcut(cmd, modifiers: flags)
        }

        let fullPath = (parentPath + [title]).joined(separator: " > ")
        return MenuItemModel(
            title: title,
            fullPath: fullPath,
            keyboardShortcut: shortcut,
            axElement: snapshot.element,
            parentTitles: parentPath
        )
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

    private func buildMenuItems(
        from snapshots: [MenuItemSnapshot],
        target: AnyObject?,
        action: Selector?,
        isSubmenu: Bool
    ) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        items.reserveCapacity(snapshots.count)

        var appleItem: NSMenuItem?
        var isFirst = true
        var needsSeparator = false

        for snapshot in snapshots {
            autoreleasepool {
                let itemData = snapshot.attributes
                let isApple = !isSubmenu && MenuAXReader.isAppleMenuItem(itemData)
                if let item = buildSingleMenuItem(
                    from: snapshot,
                    target: target,
                    action: action
                ) {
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
                        item.isAppleMenuItem = true
                        appleItem = item
                    } else {
                        items.append(item)
                    }
                }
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

    private func buildSingleMenuItem(
        from snapshot: MenuItemSnapshot,
        target: AnyObject?,
        action: Selector?
    ) -> NSMenuItem? {
        let itemData = snapshot.attributes
        let title = itemData["AXTitle"] as? String ?? ""
        let role = itemData["AXRole"] as? String ?? ""

        if title.isEmpty || role == "AXSeparator" {
            return .separator()
        }

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = snapshot.element

        item.isEnabled = itemData["AXEnabled"] as? Bool ?? false

        if let mark = itemData["AXMenuItemMarkChar"] as? String, !mark.isEmpty {
            item.state = mark == "✓" ? .on : (mark == "•" ? .mixed : .off)
        }

        setKeyboardShortcut(for: item, from: itemData)

        let hasSubmenu = handleSubmenu(for: item, root: snapshot.submenuRoot, target: target)

        if !hasSubmenu && item.isEnabled {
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

    private func handleSubmenu(
        for item: NSMenuItem,
        root: AXUIElement?,
        target: AnyObject?
    ) -> Bool {
        guard let root else { return false }

        let submenu = NSMenu(title: item.title)
        submenu.autoenablesItems = false

        submenu.delegate = target as? NSMenuDelegate
        submenu.axRootElement = root
        item.submenu = submenu

        return true
    }
}

@MainActor private var kAXRootElementAssociatedKey: UInt8 = 0
@MainActor private var kIsAppleMenuItemAssociatedKey: UInt8 = 0

@MainActor
extension NSMenu {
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

@MainActor
extension NSMenuItem {
    var isAppleMenuItem: Bool {
        get {
            (objc_getAssociatedObject(self, &kIsAppleMenuItemAssociatedKey) as? NSNumber)?.boolValue ?? false
        }
        set {
            objc_setAssociatedObject(
                self,
                &kIsAppleMenuItemAssociatedKey,
                newValue ? NSNumber(value: true) : nil,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }
}

extension NSEvent.ModifierFlags {
    static func fromAXModifiers(_ maybeMods: Int?) -> NSEvent.ModifierFlags {
        guard let mods = maybeMods else { return [.command] }
        var flags: NSEvent.ModifierFlags = []
        if mods & 1 != 0 { flags.insert(.shift) }
        if mods & 2 != 0 { flags.insert(.option) }
        if mods & 4 != 0 { flags.insert(.control) }
        if mods & 8 != 0 { flags.insert(.command) }
        if flags.isEmpty { flags.insert(.command) }
        return flags
    }
}
