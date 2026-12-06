// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation

struct BoundedAXReadEnvironment {
    var setTimeout: (AXUIElement, Float) -> AXError
    var copyAttribute: (AXUIElement, CFString) -> (error: AXError, value: CFTypeRef?)

    static var live: BoundedAXReadEnvironment {
        BoundedAXReadEnvironment(
            setTimeout: { AXUIElementSetMessagingTimeout($0, $1) },
            copyAttribute: { element, attribute in
                var value: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(element, attribute, &value)
                return (error, value)
            }
        )
    }
}

// Bounds one synchronous AX attribute read with a short messaging timeout. A hung app
// otherwise holds the calling thread for the default AX timeout of about six seconds.
enum BoundedAXRead {
    static let defaultTimeout: Float = 0.25

    static func copyAttribute(
        _ attribute: CFString,
        of element: AXUIElement,
        pid: pid_t = 0,
        timeout: Float = BoundedAXRead.defaultTimeout,
        environment: BoundedAXReadEnvironment = .live
    ) -> CFTypeRef? {
        let outcome = MainThreadAXSpanTrace.measure(.boundedRead, pid: pid) {
            read(attribute, of: element, timeout: timeout, environment: environment)
        } succeeded: {
            $0.error == .success
        } status: {
            $0.error.rawValue
        }
        guard outcome.error == .success else {
            if outcome.error == .cannotComplete {
                FallbackFiringRecorder.shared.note(.ax, "boundedReadTimeout")
                Log.ax.info("bounded AX read gave up pid=\(pid) attribute=\(attribute as String) timeout=\(timeout)s")
            }
            return nil
        }
        return outcome.value
    }

    private static func read(
        _ attribute: CFString,
        of element: AXUIElement,
        timeout: Float,
        environment: BoundedAXReadEnvironment
    ) -> (error: AXError, value: CFTypeRef?) {
        // A failed set leaves the default timeout in force, which is today's behaviour.
        _ = environment.setTimeout(element, timeout)
        defer { _ = environment.setTimeout(element, 0) }
        return environment.copyAttribute(element, attribute)
    }
}
