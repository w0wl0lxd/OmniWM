// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

@MainActor
final class DisplayConfigurationObserver: NSObject {
    enum DisplayEvent: Sendable {
        case connected(Monitor)
        case disconnected(Monitor.ID)
        case reconfigured(Monitor)
    }

    struct ConfigurationChange: Sendable {
        let disconnected: [Monitor.ID]
        let connected: [Monitor]
        let reconfigured: [Monitor]

        var isEmpty: Bool {
            disconnected.isEmpty && connected.isEmpty && reconfigured.isEmpty
        }
    }

    typealias EventHandler = @MainActor (DisplayEvent) -> Void
    typealias ConfigurationChangeHandler = @MainActor (ConfigurationChange) -> Void

    var onSampleWithoutChange: (@MainActor () -> Void)?
    private var onEvent: EventHandler?
    private var onConfigurationChange: ConfigurationChangeHandler?
    private var previousMonitors: [Monitor.ID: Monitor] = [:]
    private var debounceTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private let monitorSampler: @MainActor () -> [Monitor]

    private let debounceInterval: UInt64 = 100_000_000
    var unusableSampleRetryInterval: UInt64 = 150_000_000
    var maxUnusableSampleRetries = 8

    init(initialMonitors: [Monitor], monitorSampler: @escaping @MainActor () -> [Monitor]) {
        self.monitorSampler = monitorSampler
        super.init()
        updatePreviousMonitors(initialMonitors)

        for name in [NSApplication.didChangeScreenParametersNotification, .screenSafeApertureDidChange] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(screensDidChange),
                name: name,
                object: nil
            )
        }
        for name in [Notification.Name.menuBarHidingDidChange, .sessionScreenIsUnlocked] {
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(screensDidChange),
                name: name,
                object: nil
            )
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(screensDidChange),
                name: name,
                object: nil
            )
        }
    }

    isolated deinit {
        stop()
    }

    func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        retryTask?.cancel()
        retryTask = nil
        NotificationCenter.default.removeObserver(self, name: nil, object: nil)
        DistributedNotificationCenter.default().removeObserver(self, name: nil, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: nil, object: nil)
    }

    func setEventHandler(_ handler: @escaping EventHandler) {
        onEvent = handler
    }

    func setConfigurationChangeHandler(_ handler: @escaping ConfigurationChangeHandler) {
        onConfigurationChange = handler
    }

    @objc private nonisolated func screensDidChange() {
        ScreenCoordinateSpace.invalidateCache()
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                ScreenCoordinateSpace.refreshCache()
            }
        }
        Task { @MainActor [weak self] in
            ScreenCoordinateSpace.refreshCache()
            self?.debouncedScreenChange()
        }
    }

    private func debouncedScreenChange() {
        debounceTask?.cancel()
        retryTask?.cancel()
        retryTask = nil
        let interval = debounceInterval

        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: interval)
            } catch { return }
            guard let self, !Task.isCancelled else { return }
            sampleNow()
        }
    }

    func syncBaselineMonitors(_ monitors: [Monitor]) {
        guard Monitor.isUsableConfiguration(monitors) else { return }
        updatePreviousMonitors(monitors)
    }

    func sampleNow() {
        retryTask?.cancel()
        retryTask = nil
        _ = sampleCurrentMonitors(scheduleRetryOnUnusable: true)
    }

    @discardableResult
    private func sampleCurrentMonitors(scheduleRetryOnUnusable: Bool) -> Bool {
        ScreenCoordinateSpace.invalidateCache()
        ScreenCoordinateSpace.refreshCache()
        let currentMonitors = monitorSampler()
        guard Monitor.isUsableConfiguration(currentMonitors) else {
            if scheduleRetryOnUnusable {
                scheduleUnusableSampleRetry()
            }
            return false
        }
        let currentById = Dictionary(currentMonitors.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        guard currentById != previousMonitors else {
            onSampleWithoutChange?()
            return true
        }
        let currentIds = Set(currentById.keys)
        let previousIds = Set(previousMonitors.keys)

        let disconnectedIds = previousIds.subtracting(currentIds)
            .sorted { $0.displayId < $1.displayId }
        for monitorId in disconnectedIds {
            onEvent?(.disconnected(monitorId))
        }

        let connectedMonitors = currentIds.subtracting(previousIds)
            .sorted { $0.displayId < $1.displayId }
            .compactMap { currentById[$0] }
        for monitor in connectedMonitors {
            onEvent?(.connected(monitor))
        }

        let existingIds = currentIds.intersection(previousIds)
            .sorted { $0.displayId < $1.displayId }
        var reconfiguredMonitors: [Monitor] = []
        for monitorId in existingIds {
            guard let current = currentById[monitorId],
                  let previous = previousMonitors[monitorId] else { continue }

            if Self.requiresReconfiguration(previous: previous, current: current) {
                reconfiguredMonitors.append(current)
                onEvent?(.reconfigured(current))
            }
        }

        let change = ConfigurationChange(
            disconnected: disconnectedIds,
            connected: connectedMonitors,
            reconfigured: reconfiguredMonitors
        )
        if !change.isEmpty {
            onConfigurationChange?(change)
        }

        updatePreviousMonitors(currentMonitors)
        return true
    }

    func scheduleUnusableSampleRetry() {
        let attempts = maxUnusableSampleRetries
        guard attempts > 0 else { return }
        let interval = unusableSampleRetryInterval
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            for _ in 0 ..< attempts {
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch { return }
                guard let self, !Task.isCancelled else { return }
                if sampleCurrentMonitors(scheduleRetryOnUnusable: false) {
                    retryTask = nil
                    return
                }
            }
            self?.retryTask = nil
        }
    }

    static func requiresReconfiguration(previous: Monitor, current: Monitor) -> Bool {
        previous != current
    }

    private func updatePreviousMonitors(_ monitors: [Monitor]) {
        previousMonitors = Dictionary(monitors.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }
}

extension Notification.Name {
    static let screenSafeApertureDidChange = Notification.Name("_NSScreenDidChangeSafeApertureNotification")
    fileprivate static let sessionScreenIsUnlocked = Notification.Name("com.apple.screenIsUnlocked")
}
