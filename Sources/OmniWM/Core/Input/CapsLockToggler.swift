// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import IOKit
import IOKit.hidsystem

struct CapsLockToggler: ~Copyable {
    private var hidConnection: io_connect_t = 0

    deinit {
        if hidConnection != 0 {
            IOServiceClose(hidConnection)
        }
    }

    @discardableResult
    mutating func toggle() -> Bool {
        for _ in 0 ..< 2 {
            guard let connection = connection() else { return false }
            var isLocked = false
            if IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &isLocked) == KERN_SUCCESS,
               IOHIDSetModifierLockState(connection, Int32(kIOHIDCapsLockState), !isLocked) == KERN_SUCCESS
            {
                return true
            }
            closeConnection()
        }
        return false
    }

    private mutating func closeConnection() {
        guard hidConnection != 0 else { return }
        IOServiceClose(hidConnection)
        hidConnection = 0
    }

    private mutating func connection() -> io_connect_t? {
        if hidConnection != 0 {
            return hidConnection
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var nextConnection: io_connect_t = 0
        guard IOServiceOpen(
            service,
            mach_task_self_,
            UInt32(kIOHIDParamConnectType),
            &nextConnection
        ) == KERN_SUCCESS else {
            return nil
        }

        hidConnection = nextConnection
        return nextConnection
    }
}
