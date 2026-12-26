// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Dispatch
import Foundation

struct AXFrameMessenger: Sendable {
    static let frameWriteTimeout: Float = 1
    static let unbounded = AXFrameMessenger(timeout: nil)
    static let bounded = AXFrameMessenger(timeout: frameWriteTimeout)

    let timeout: Float?
    var setTimeout: @Sendable (AXUIElement, Float) -> Void = { _ = AXUIElementSetMessagingTimeout($0, $1) }
    var writeAttribute: @Sendable (AXUIElement, CFString, CFTypeRef) -> AXError = {
        AXUIElementSetAttributeValue($0, $1, $2)
    }

    var copyAttribute: @Sendable (AXUIElement, CFString) -> (error: AXError, value: CFTypeRef?) = {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue($0, $1, &value)
        return (error, value)
    }

    var readFrame: @Sendable (AXWindowRef) -> CGRect? = { try? AXWindowService.frame($0) }
    var uptimeNanoseconds: @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }

    func write(
        _ value: CFTypeRef,
        to attribute: CFString,
        of element: AXUIElement
    ) -> (error: AXError, timedOut: Bool) {
        let call = bounded(element) { writeAttribute(element, attribute, value) }
        return (call.value, call.reachedTimeout && call.value == .cannotComplete)
    }

    func copy(_ attribute: CFString, of element: AXUIElement) -> (value: CFTypeRef?, timedOut: Bool) {
        let call = bounded(element) { copyAttribute(element, attribute) }
        let value = call.value.error == .success ? call.value.value : nil
        return (value, call.reachedTimeout && call.value.error == .cannotComplete)
    }

    func frame(of window: AXWindowRef) -> (value: CGRect?, timedOut: Bool) {
        let call = bounded(window.element) { readFrame(window) }
        return (call.value, call.reachedTimeout && call.value == nil)
    }

    private func bounded<Value>(
        _ element: AXUIElement,
        _ body: () -> Value
    ) -> (value: Value, reachedTimeout: Bool) {
        guard let timeout else { return (body(), false) }
        setTimeout(element, timeout)
        defer { setTimeout(element, 0) }
        let startedNs = uptimeNanoseconds()
        let value = body()
        let elapsedNs = uptimeNanoseconds() &- startedNs
        return (value, Double(elapsedNs) >= Double(timeout) * 900_000_000)
    }
}
