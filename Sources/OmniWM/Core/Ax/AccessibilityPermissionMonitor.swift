// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation

@MainActor
final class AccessibilityPermissionMonitor {
    static let shared = AccessibilityPermissionMonitor()

    // Poll fast only while the permission is missing, so that a grant shows up within a second.
    // A granted permission is re-read slowly, on app activation, and on the system notification.
    nonisolated static let deniedPollInterval: Duration = .seconds(1)
    nonisolated static let grantedPollInterval: Duration = .seconds(10)

    private var task: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var activationTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<Bool>.Continuation] = [:]
    private let isTrusted: @MainActor () -> Bool
    private(set) var isGranted: Bool

    init(
        isTrusted: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() },
        deniedPollInterval: Duration = AccessibilityPermissionMonitor.deniedPollInterval,
        grantedPollInterval: Duration = AccessibilityPermissionMonitor.grantedPollInterval,
        sleep: @escaping @Sendable (Duration) async -> Void = { interval in
            try? await Task.sleep(for: interval, tolerance: interval)
        },
        observesSystemNotifications: Bool = true
    ) {
        self.isTrusted = isTrusted
        isGranted = isTrusted()
        if observesSystemNotifications {
            task = Task { [weak self] in
                let notifications = DistributedNotificationCenter.default()
                    .notifications(named: Notification.Name("com.apple.accessibility.api"))
                for await _ in notifications {
                    try? await Task.sleep(for: .milliseconds(250))
                    self?.refresh()
                }
            }
            activationTask = Task { [weak self] in
                let activations = NotificationCenter.default
                    .notifications(named: NSApplication.didBecomeActiveNotification)
                for await _ in activations {
                    self?.refresh()
                }
            }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let granted = self?.isGranted else { return }
                await sleep(granted ? grantedPollInterval : deniedPollInterval)
                self?.refresh()
            }
        }
    }

    deinit {
        task?.cancel()
        pollTask?.cancel()
        activationTask?.cancel()
        let currentContinuations = Array(continuations.values)
        for continuation in currentContinuations {
            continuation.finish()
        }
    }

    func refresh() {
        yield(isTrusted())
    }

    func stream(initial: Bool = true) -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            if initial { continuation.yield(isGranted) }
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.continuations[id] = nil }
            }
        }
    }

    private func yield(_ value: Bool) {
        guard value != isGranted else { return }
        isGranted = value
        for continuation in continuations.values {
            continuation.yield(value)
        }
    }
}
