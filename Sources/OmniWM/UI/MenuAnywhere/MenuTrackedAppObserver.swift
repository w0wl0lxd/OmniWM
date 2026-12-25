// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class MenuTrackedAppObserver {
    private let notificationCenter: NotificationCenter
    private var observers: [NSObjectProtocol] = []

    init(notificationCenter: NotificationCenter) {
        self.notificationCenter = notificationCenter
    }

    isolated deinit {
        stop()
    }

    func start(trackedPID: pid_t, onInterruption: @escaping @MainActor @Sendable () -> Void) {
        stop()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        observers = [
            observe(NSWorkspace.didTerminateApplicationNotification, onInterruption) { $0 == trackedPID },
            observe(NSWorkspace.didActivateApplicationNotification, onInterruption) {
                $0 != trackedPID && $0 != ownPID
            }
        ]
    }

    func stop() {
        observers.forEach(notificationCenter.removeObserver)
        observers.removeAll()
    }

    private func observe(
        _ name: Notification.Name,
        _ onInterruption: @escaping @MainActor @Sendable () -> Void,
        when interrupts: @escaping @Sendable (pid_t) -> Bool
    ) -> NSObjectProtocol {
        notificationCenter.addObserver(forName: name, object: nil, queue: .main) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let pid = app?.processIdentifier, interrupts(pid) else { return }
            MainActor.assumeIsolated {
                onInterruption()
            }
        }
    }
}
