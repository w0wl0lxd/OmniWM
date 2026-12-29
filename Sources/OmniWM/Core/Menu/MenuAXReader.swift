// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation

enum MenuExtractionError: LocalizedError, Equatable {
    case ax(AXError)
    case invalidResponse
    case deadlineExceeded

    var errorDescription: String? {
        switch self {
        case let .ax(error):
            "Menu accessibility read failed (AXError \(error.rawValue))."
        case .invalidResponse:
            "Menu accessibility returned an unexpected attribute value."
        case .deadlineExceeded:
            "Menu extraction exceeded its deadline."
        }
    }
}

struct MenuAXDeadline {
    let expiresAt: TimeInterval

    init(start: TimeInterval, timeout: TimeInterval) {
        expiresAt = start + timeout
    }

    func remaining(at time: TimeInterval) throws -> Float {
        let remaining = Float(expiresAt - time)
        guard remaining.isFinite, remaining > 0 else { throw MenuExtractionError.deadlineExceeded }
        return remaining
    }
}

struct MenuExtractorEnvironment {
    var now: () -> TimeInterval
    var readAttribute: (AXUIElement, CFString, Float) throws -> Any?
    var readAttributes: (AXUIElement, CFArray, Float) throws -> [Any]

    static var live: MenuExtractorEnvironment {
        MenuExtractorEnvironment(
            now: { ProcessInfo.processInfo.systemUptime },
            readAttribute: readMenuAttribute,
            readAttributes: readMenuAttributes
        )
    }
}

struct MenuItemSnapshot {
    let element: AXUIElement
    let attributes: [String: Any]
    let submenuRoot: AXUIElement?
}

struct MenuAXReader {
    static let paletteAttributeKeys = [
        "AXTitle", "AXRole", "AXRoleDescription", "AXEnabled",
        "AXMenuItemMarkChar", "AXMenuItemCmdChar", "AXMenuItemCmdModifiers", "AXChildren"
    ]
    static let itemAttributeKeys = paletteAttributeKeys + ["AXIdentifier"]
    static let flattenDefaultTimeout: TimeInterval = 0.75
    static let flattenMaxDepth = 8
    static let flattenMaxItems = 2000

    private let environment: MenuExtractorEnvironment
    private let submenuTimeout: TimeInterval

    init(environment: MenuExtractorEnvironment, submenuTimeout: TimeInterval) {
        self.environment = environment
        self.submenuTimeout = submenuTimeout
    }

    func readMenuBar(for pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        let timeout = Float(max(0.05, submenuTimeout))
        guard let value = (try? environment.readAttribute(app, kAXMenuBarAttribute as CFString, timeout)) ?? nil else {
            return nil
        }
        return AXUIElement.from(value as CFTypeRef)
    }

    func readAllMenuBarSnapshots(from element: AXUIElement) throws -> [MenuItemSnapshot] {
        let deadline = MenuAXDeadline(start: environment.now(), timeout: submenuTimeout)
        let children = try readChildren(from: element, deadline: deadline)
        var results: [MenuItemSnapshot] = []
        results.reserveCapacity(children.count)
        var failure: (any Error)?
        for child in children {
            do {
                let attributes = try readItemAttributes(
                    from: child,
                    names: Self.itemAttributeKeys,
                    deadline: deadline
                )
                let submenuRoot = try readSubmenuRootLenient(from: attributes, deadline: deadline)
                results.append(MenuItemSnapshot(element: child, attributes: attributes, submenuRoot: submenuRoot))
            } catch {
                failure = error
                if isExpired(deadline) { break }
            }
        }
        if results.isEmpty, let failure { throw failure }
        return results
    }

    func readSubmenuSnapshots(from element: AXUIElement) throws -> [MenuItemSnapshot] {
        let deadline = MenuAXDeadline(start: environment.now(), timeout: submenuTimeout)
        return try readSnapshots(from: element, content: nil, deadline: deadline)
    }

    func readMenuBarSnapshots(from element: AXUIElement, content: MenuContent) throws -> [MenuItemSnapshot] {
        let deadline = MenuAXDeadline(start: environment.now(), timeout: submenuTimeout)
        return try readSnapshots(from: element, content: content, deadline: deadline)
    }

    func readChildren(from element: AXUIElement, deadline: MenuAXDeadline) throws -> [AXUIElement] {
        let value = try environment.readAttribute(
            element,
            kAXChildrenAttribute as CFString,
            deadline.remaining(at: environment.now())
        )
        guard let children = value as? [AXUIElement] else {
            throw MenuExtractionError.invalidResponse
        }
        return children
    }

    func readItemAttributes(
        from element: AXUIElement,
        names: [String] = MenuAXReader.paletteAttributeKeys,
        deadline: MenuAXDeadline
    ) throws -> [String: Any] {
        let values = try environment.readAttributes(
            element,
            names as CFArray,
            deadline.remaining(at: environment.now())
        )
        return try Self.decodeAttributeValues(names: names, values: values)
    }

    func readSubmenuRootLenient(from attributes: [String: Any], deadline: MenuAXDeadline) throws -> AXUIElement? {
        guard let children = attributes[kAXChildrenAttribute as String] as? [AXUIElement],
              let submenuRoot = children.first
        else { return nil }
        let roleValue = try environment.readAttribute(
            submenuRoot,
            kAXRoleAttribute as CFString,
            deadline.remaining(at: environment.now())
        )
        return roleValue as? String == (kAXMenuRole as String) ? submenuRoot : nil
    }

    func makeDeadline(timeout: TimeInterval) -> MenuAXDeadline {
        MenuAXDeadline(start: environment.now(), timeout: timeout)
    }

    func isExpired(_ deadline: MenuAXDeadline) -> Bool {
        (try? deadline.remaining(at: environment.now())) == nil
    }

    private func readSnapshots(
        from element: AXUIElement,
        content: MenuContent?,
        deadline: MenuAXDeadline
    ) throws -> [MenuItemSnapshot] {
        let childrenValue = try environment.readAttribute(
            element,
            kAXChildrenAttribute as CFString,
            deadline.remaining(at: environment.now())
        )
        guard let childrenValue,
              let children = childrenValue as? [AXUIElement]
        else {
            throw MenuExtractionError.invalidResponse
        }

        let attributes = Self.itemAttributeKeys as CFArray
        var snapshots: [MenuItemSnapshot] = []
        snapshots.reserveCapacity(children.count)

        for child in children {
            let values = try environment.readAttributes(
                child,
                attributes,
                deadline.remaining(at: environment.now())
            )
            var decoded = try Self.decodeAttributeValues(
                names: Self.itemAttributeKeys,
                values: values
            )
            let role = try Self.validateMenuItemAttributes(&decoded)
            let isApple = Self.isAppleMenuItem(decoded)
            if content == .application, isApple { continue }
            if content == .apple, !isApple { continue }
            let submenuRoot = try readSubmenuRoot(
                from: decoded,
                role: role,
                deadline: deadline
            )
            if content == .apple {
                guard let submenuRoot else { throw MenuExtractionError.invalidResponse }
                return try readSnapshots(from: submenuRoot, content: nil, deadline: deadline)
            }
            snapshots.append(
                MenuItemSnapshot(
                    element: child,
                    attributes: decoded,
                    submenuRoot: submenuRoot
                )
            )
        }

        if content == .apple { throw MenuExtractionError.invalidResponse }
        return snapshots
    }

    static func isAppleMenuItem(_ attributes: [String: Any]) -> Bool {
        (attributes[kAXTitleAttribute as String] as? String) == "Apple"
            || (attributes[kAXRoleDescriptionAttribute as String] as? String) == "Apple menu"
    }

    private func readSubmenuRoot(
        from attributes: [String: Any],
        role: String,
        deadline: MenuAXDeadline
    ) throws -> AXUIElement? {
        guard role != "AXSeparator",
              let childrenValue = attributes[kAXChildrenAttribute as String]
        else {
            return nil
        }
        guard let children = childrenValue as? [AXUIElement] else {
            throw MenuExtractionError.invalidResponse
        }
        guard let submenuRoot = children.first else { return nil }

        let roleValue = try environment.readAttribute(
            submenuRoot,
            kAXRoleAttribute as CFString,
            deadline.remaining(at: environment.now())
        )
        guard let submenuRole = roleValue as? String,
              submenuRole == (kAXMenuRole as String)
        else {
            throw MenuExtractionError.invalidResponse
        }
        return submenuRoot
    }

    static func decodeAttributeValues(
        names: [String],
        values: [Any]
    ) throws -> [String: Any] {
        guard names.count == values.count else {
            throw MenuExtractionError.invalidResponse
        }

        var decoded: [String: Any] = [:]
        decoded.reserveCapacity(names.count)
        for (name, value) in zip(names, values) {
            if let value = try decodedAttributeValue(value) {
                decoded[name] = value
            }
        }
        return decoded
    }

    private static func decodedAttributeValue(_ value: Any) throws -> Any? {
        let cfValue = value as CFTypeRef
        let typeId = CFGetTypeID(cfValue)
        if typeId == CFNullGetTypeID() {
            return nil
        }
        guard typeId == AXValueGetTypeID() else {
            return value
        }

        let axValue = unsafeDowncast(cfValue, to: AXValue.self)
        guard AXValueGetType(axValue) == .axError else {
            return value
        }
        var error = AXError.success
        guard AXValueGetValue(axValue, .axError, &error) else {
            throw MenuExtractionError.invalidResponse
        }
        switch error {
        case .attributeUnsupported,
             .noValue:
            return nil
        default:
            throw MenuExtractionError.ax(error)
        }
    }

    private static func validateMenuItemAttributes(_ attributes: inout [String: Any]) throws -> String {
        guard let role = attributes[kAXRoleAttribute as String] as? String else {
            throw MenuExtractionError.invalidResponse
        }
        if role != "AXSeparator" {
            guard attributes[kAXTitleAttribute as String] is String else {
                throw MenuExtractionError.invalidResponse
            }
        }
        try validateOptionalType(String.self, key: kAXRoleDescriptionAttribute as String, in: attributes)
        try validateOptionalType(Bool.self, key: kAXEnabledAttribute as String, in: attributes)
        try validateOptionalType(String.self, key: kAXMenuItemMarkCharAttribute as String, in: attributes)
        try validateOptionalType(String.self, key: kAXMenuItemCmdCharAttribute as String, in: attributes)
        try validateOptionalType(Int.self, key: kAXMenuItemCmdModifiersAttribute as String, in: attributes)
        try validateOptionalType([AXUIElement].self, key: kAXChildrenAttribute as String, in: attributes)
        if attributes[kAXEnabledAttribute as String] == nil {
            attributes[kAXEnabledAttribute as String] = false
        }
        return role
    }

    private static func validateOptionalType<T>(
        _: T.Type,
        key: String,
        in attributes: [String: Any]
    ) throws {
        guard let value = attributes[key] else { return }
        guard value is T else { throw MenuExtractionError.invalidResponse }
    }
}

private func readMenuAttribute(
    _ element: AXUIElement,
    _ attribute: CFString,
    _ timeout: Float
) throws -> Any? {
    try MenuAXReader.withMessagingTimeout(on: element, timeout: timeout) {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard result == .success else { throw MenuExtractionError.ax(result) }
        return value
    }
}

private func readMenuAttributes(
    _ element: AXUIElement,
    _ attributes: CFArray,
    _ timeout: Float
) throws -> [Any] {
    try MenuAXReader.withMessagingTimeout(on: element, timeout: timeout) {
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element,
            attributes,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &values
        )
        guard result == .success else { throw MenuExtractionError.ax(result) }
        guard let values = values as? [Any] else {
            throw MenuExtractionError.invalidResponse
        }
        return values
    }
}

extension MenuAXReader {
    static func withMessagingTimeout<T>(
        on element: AXUIElement,
        timeout: Float,
        setter: (AXUIElement, Float) -> AXError = { AXUIElementSetMessagingTimeout($0, $1) },
        operation: () throws -> T
    ) throws -> T {
        let result = setter(element, timeout)
        guard result == .success else { throw MenuExtractionError.ax(result) }
        defer { _ = setter(element, 0) }
        return try operation()
    }
}
