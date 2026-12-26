// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin

public struct ThreadScheduling: Equatable, Sendable {
    static let ordinaryBasePriority = 31

    let basePriority: Int
    let requestedQoS: String

    var isThrottled: Bool {
        basePriority < Self.ordinaryBasePriority
    }

    @MainActor
    public static func prepareMainThread() {
        let result = raiseCurrentThreadToUserInteractive()
        if result != 0 {
            Log.lifecycle.error("Could not request user-interactive QoS for the main thread (error \(result))")
        }
        guard let scheduling = current(), scheduling.isThrottled else { return }
        Log.lifecycle.notice(
            "macOS holds the main thread at base priority \(scheduling.basePriority), below ordinary processes;"
                + " a launchd agent needs ProcessType Interactive"
        )
    }

    static func raiseCurrentThreadToUserInteractive() -> Int32 {
        guard qos_class_self().rawValue < QOS_CLASS_USER_INTERACTIVE.rawValue else { return 0 }
        return pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
    }

    static func current() -> ThreadScheduling? {
        var info = thread_extended_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<thread_extended_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                thread_info(
                    pthread_mach_thread_np(pthread_self()),
                    thread_flavor_t(THREAD_EXTENDED_INFO),
                    rebound,
                    &count
                )
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return ThreadScheduling(
            basePriority: Int(info.pth_priority),
            requestedQoS: name(of: qos_class_self())
        )
    }

    static func name(of qos: qos_class_t) -> String {
        switch qos {
        case QOS_CLASS_USER_INTERACTIVE: "user-interactive"
        case QOS_CLASS_USER_INITIATED: "user-initiated"
        case QOS_CLASS_DEFAULT: "default"
        case QOS_CLASS_UTILITY: "utility"
        case QOS_CLASS_BACKGROUND: "background"
        default: "unspecified"
        }
    }
}
