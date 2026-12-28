// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation
import QuartzCore

struct TitleBarHit: Equatable {
    enum BarPlacement: Equatable {
        case otherWindow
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
        case .otherWindow,
             .outsideBar:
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

    @MainActor
    static func isTitleBar(of window: NSWindow, at location: CGPoint) -> Bool {
        let point = window.convertPoint(fromScreen: location)
        return point.y >= window.contentLayoutRect.maxY
            && window.contentView?.superview?.hitTest(point)?.mouseDownCanMoveWindow == true
    }

    static func hitsTabControl<Element>(
        at point: CGPoint,
        among siblings: [Element],
        role: (Element) -> String?,
        frame: (Element) -> CGRect?,
        children: (Element) -> [Element]
    ) -> Bool {
        for strip in siblings where role(strip) == kAXTabGroupRole && frame(strip)?.contains(point) == true {
            for tab in children(strip) where frame(tab)?.contains(point) == true {
                if children(tab).contains(where: { role($0) == kAXButtonRole && frame($0)?.contains(point) == true }) {
                    return true
                }
            }
        }
        return false
    }

    static func hit(pid: pid_t, at point: CGPoint, expectedWindow: AXUIElement?) -> TitleBarHit? {
        hit(
            pid: pid,
            atWindowServerPoint: ScreenCoordinateSpace.toWindowServer(point: point),
            expectedWindow: expectedWindow,
            io: .live
        )
    }

    static func hit(
        pid: pid_t,
        atWindowServerPoint location: CGPoint,
        expectedWindow: AXUIElement? = nil,
        io: ProbeIO
    ) -> TitleBarHit? {
        let probe = AccessibilityProbe(deadline: io.now() + budget, io: io)
        let hit = probe.hit(pid: pid, at: location, expectedWindow: expectedWindow)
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

    func hit(pid: pid_t, at location: CGPoint, expectedWindow: AXUIElement?) -> TitleBarHit? {
        let app = io.createApplication(pid)
        guard let element: AXUIElement = withTimeout(on: app, {
            let (error, found) = io.copyElementAtPosition(app, Float(location.x), Float(location.y))
            guard error == .success else { return nil }
            return found
        }) else { return nil }
        guard let owner = window(of: element) else {
            return expectedWindow != nil ? TitleBarHit(role: nil, placement: .otherWindow) : nil
        }
        if let expectedWindow, !CFEqual(owner, expectedWindow) {
            return TitleBarHit(role: nil, placement: .otherWindow)
        }
        let role = string(element, kAXRoleAttribute)
        guard let bar = barFrame(of: owner) else {
            return TitleBarHit(role: role)
        }
        guard bar.contains(location) else {
            return TitleBarHit(role: role, placement: .outsideBar)
        }
        let withinBar = frame(of: element).map { $0.maxY <= bar.maxY + 1 } ?? true
        if withinBar, role == kAXGroupRole, let parent = elementAttribute(element, kAXParentAttribute),
           TitleBarHitTest.hitsTabControl(
               at: location,
               among: children(of: parent, recordsFailure: false),
               role: { self.string($0, kAXRoleAttribute, recordsFailure: false) },
               frame: { self.frame(of: $0, recordsFailure: false) },
               children: { self.children(of: $0, recordsFailure: false) }
           )
        {
            return nil
        }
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
        if let close = elementAttribute(window, kAXCloseButtonAttribute).flatMap({ frame(of: $0) }) {
            let depth = 2 * (close.minY - windowFrame.minY) + close.height
            bar = CGRect(x: windowFrame.minX, y: windowFrame.minY, width: windowFrame.width, height: depth)
        }
        if let toolbar = toolbarFrame(of: window) {
            bar = bar.map { $0.union(toolbar) } ?? toolbar
        }
        return bar
    }

    private func toolbarFrame(of window: AXUIElement) -> CGRect? {
        guard let toolbar = children(of: window).first(where: {
            string($0, kAXRoleAttribute, recordsFailure: false) == kAXToolbarRole
        })
        else { return nil }
        return frame(of: toolbar)
    }

    private func children(of element: AXUIElement, recordsFailure: Bool = true) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute, recordsFailure: recordsFailure) as? [AXUIElement] ?? []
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

    private func frame(of element: AXUIElement, recordsFailure: Bool = true) -> CGRect? {
        if let value = attribute(element, "AXFrame", recordsFailure: recordsFailure),
           CFGetTypeID(value) == AXValueGetTypeID()
        {
            var rect = CGRect.zero
            if AXValueGetValue(unsafeDowncast(value as AnyObject, to: AXValue.self), .cgRect, &rect) {
                return rect
            }
        }
        guard let positionValue = attribute(element, kAXPositionAttribute, recordsFailure: recordsFailure),
              let sizeValue = attribute(element, kAXSizeAttribute, recordsFailure: recordsFailure),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(positionValue as AnyObject, to: AXValue.self), .cgPoint, &position),
              AXValueGetValue(unsafeDowncast(sizeValue as AnyObject, to: AXValue.self), .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }
}
