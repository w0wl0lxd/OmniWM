// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
import QuartzCore

struct TitleBarHit: Equatable {
    enum BarPlacement: Equatable {
        case windowHasNoBar
        case outsideBar
        case insideBar(elementWithinBar: Bool)
    }

    let role: String?
    var subrole: String?
    var placement: BarPlacement = .windowHasNoBar
}

enum TitleBarHitTest {
    static let messagingTimeout: Float = 0.05
    static let budget: CFTimeInterval = 0.12

    static let backgroundRoles: Set<String> = [
        kAXWindowRole,
        kAXToolbarRole,
        kAXTabGroupRole,
        kAXGroupRole,
        kAXStaticTextRole
    ]

    static let controlRoles: Set<String> = [
        kAXButtonRole,
        kAXRadioButtonRole,
        kAXCheckBoxRole,
        kAXTextFieldRole,
        kAXTextAreaRole,
        kAXComboBoxRole,
        kAXPopUpButtonRole,
        kAXMenuButtonRole,
        kAXSliderRole,
        kAXIncrementorRole,
        kAXDisclosureTriangleRole,
        kAXColorWellRole,
        "AXLink"
    ]

    static let tabButtonSubrole = "AXTabButton"

    static func isWindowBackground(role: String?) -> Bool {
        role.map(backgroundRoles.contains) ?? false
    }

    static func isControl(role: String?, subrole: String? = nil) -> Bool {
        subrole != tabButtonSubrole && (role.map(controlRoles.contains) ?? false)
    }

    static func isTitleBar(_ hit: TitleBarHit?) -> Bool {
        guard let hit else { return false }
        switch hit.placement {
        case .windowHasNoBar:
            return isWindowBackground(role: hit.role)
        case .outsideBar:
            return false
        case let .insideBar(elementWithinBar):
            return isWindowBackground(role: hit.role)
                || !(isControl(role: hit.role, subrole: hit.subrole) && elementWithinBar)
        }
    }

    struct ProbeIO {
        var now: () -> CFTimeInterval = CACurrentMediaTime
        var createApplication: (pid_t) -> AXUIElement = AXUIElementCreateApplication
        var setMessagingTimeout: (AXUIElement, Float) -> Void = { element, timeout in
            AXUIElementSetMessagingTimeout(element, timeout)
        }

        var copyElementAtPosition: (AXUIElement, Float, Float) -> (AXError, AXUIElement?) = { app, x, y in
            var found: AXUIElement?
            let error = AXUIElementCopyElementAtPosition(app, x, y, &found)
            return (error, found)
        }

        var copyAttributeValue: (AXUIElement, CFString) -> (AXError, CFTypeRef?) = { element, name in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, name, &value)
            return (error, value)
        }

        static var live: ProbeIO {
            ProbeIO()
        }
    }

    static func hit(pid: pid_t, at point: CGPoint) -> TitleBarHit? {
        hit(pid: pid, atWindowServerPoint: ScreenCoordinateSpace.toWindowServer(point: point), io: .live)
    }

    static func hit(pid: pid_t, atWindowServerPoint location: CGPoint, io: ProbeIO) -> TitleBarHit? {
        let probe = AccessibilityProbe(deadline: io.now() + budget, io: io)
        let hit = probe.hit(pid: pid, at: location)
        return probe.ranOutOfTime || probe.readFailed ? nil : hit
    }

    static func isFailedRead(_ error: AXError) -> Bool {
        switch error {
        case .success,
             .noValue,
             .attributeUnsupported:
            false
        default:
            true
        }
    }
}

private final class AccessibilityProbe {
    private let deadline: CFTimeInterval
    private let io: TitleBarHitTest.ProbeIO
    private(set) var ranOutOfTime = false
    private(set) var readFailed = false

    init(deadline: CFTimeInterval, io: TitleBarHitTest.ProbeIO) {
        self.deadline = deadline
        self.io = io
    }

    func hit(pid: pid_t, at location: CGPoint) -> TitleBarHit? {
        let app = io.createApplication(pid)
        guard let element: AXUIElement = withTimeout(on: app, {
            let (error, found) = io.copyElementAtPosition(app, Float(location.x), Float(location.y))
            guard error == .success else { return nil }
            return found
        }) else { return nil }
        let role = string(element, kAXRoleAttribute)
        guard let bar = window(of: element).flatMap(barFrame(of:)) else {
            return TitleBarHit(role: role)
        }
        guard bar.contains(location) else {
            return TitleBarHit(role: role, placement: .outsideBar)
        }
        let withinBar = frame(of: element).map { $0.maxY <= bar.maxY + 1 } ?? true
        return TitleBarHit(
            role: role,
            subrole: string(element, kAXSubroleAttribute),
            placement: .insideBar(elementWithinBar: withinBar)
        )
    }

    private func withTimeout<T>(on element: AXUIElement, _ body: () -> T?) -> T? {
        let remaining = deadline - io.now()
        guard remaining > 0 else {
            ranOutOfTime = true
            return nil
        }
        io.setMessagingTimeout(element, min(TitleBarHitTest.messagingTimeout, Float(remaining)))
        defer { io.setMessagingTimeout(element, 0) }
        return body()
    }

    private func window(of element: AXUIElement) -> AXUIElement? {
        if let window = elementAttribute(element, kAXWindowAttribute) { return window }
        var current = element
        for _ in 0 ..< 16 {
            if string(current, kAXRoleAttribute) == kAXWindowRole { return current }
            guard let parent = elementAttribute(current, kAXParentAttribute) else { return nil }
            current = parent
        }
        return nil
    }

    private func barFrame(of window: AXUIElement) -> CGRect? {
        guard let windowFrame = frame(of: window) else { return nil }
        var bar: CGRect?
        if let close = elementAttribute(window, kAXCloseButtonAttribute).flatMap(frame(of:)) {
            let depth = 2 * (close.minY - windowFrame.minY) + close.height
            bar = CGRect(x: windowFrame.minX, y: windowFrame.minY, width: windowFrame.width, height: depth)
        }
        if let toolbar = toolbarFrame(of: window) {
            bar = bar.map { $0.union(toolbar) } ?? toolbar
        }
        return bar
    }

    private func toolbarFrame(of window: AXUIElement) -> CGRect? {
        guard let value = attribute(window, kAXChildrenAttribute),
              let children = value as? [AXUIElement],
              let toolbar = children.first(where: {
                  string($0, kAXRoleAttribute, recordsFailure: false) == kAXToolbarRole
              })
        else { return nil }
        return frame(of: toolbar)
    }

    private func attribute(_ element: AXUIElement, _ name: String, recordsFailure: Bool = true) -> CFTypeRef? {
        withTimeout(on: element) {
            let (error, value) = io.copyAttributeValue(element, name as CFString)
            guard error == .success else {
                if recordsFailure, TitleBarHitTest.isFailedRead(error) { readFailed = true }
                return nil
            }
            return value
        }
    }

    private func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        AXUIElement.from(attribute(element, name))
    }

    private func string(_ element: AXUIElement, _ name: String, recordsFailure: Bool = true) -> String? {
        attribute(element, name, recordsFailure: recordsFailure) as? String
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        guard let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(value as AnyObject, to: AXValue.self), .cgRect, &rect) else { return nil }
        return rect
    }
}
