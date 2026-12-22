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

    typealias EventHandler = @MainActor (DisplayEvent) -> Void

    private static let unusableSampleRetryDelays: [Duration] = [
        .milliseconds(100),
        .milliseconds(250),
        .milliseconds(500),
        .seconds(1)
    ]

    private var onEvent: EventHandler?
    private var previousMonitors: [Monitor.ID: Monitor] = [:]
    private var observerRegistrations: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var debounceTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private let monitorSampler: @MainActor () -> [Monitor]
    var retrySleeper: @MainActor (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }

    private let debounceInterval: UInt64 = 100_000_000

    init(initialMonitors: [Monitor], monitorSampler: @escaping @MainActor () -> [Monitor]) {
        self.monitorSampler = monitorSampler
        super.init()
        updatePreviousMonitors(initialMonitors)

        let defaultCenter = NotificationCenter.default
        for name in [NSApplication.didChangeScreenParametersNotification, .screenSafeApertureDidChange] {
            registerObserver(on: defaultCenter, name: name) { [weak self] in
                self?.debouncedScreenChange()
            }
        }
        let distributedCenter = DistributedNotificationCenter.default()
        registerObserver(on: distributedCenter, name: .menuBarHidingDidChange) { [weak self] in
            self?.debouncedScreenChange()
        }
        registerObserver(
            on: distributedCenter,
            name: NSNotification.Name("com.apple.screenIsUnlocked")
        ) { [weak self] in
            self?.resampleAfterSystemTransition()
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            registerObserver(on: workspaceCenter, name: name) { [weak self] in
                self?.resampleAfterSystemTransition()
            }
        }
    }

    isolated deinit {
        stop()
    }

    private func registerObserver(
        on center: NotificationCenter,
        name: Notification.Name,
        handler: @escaping @MainActor () -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { @MainActor in
                handler()
            }
        }
        observerRegistrations.append((center: center, token: token))
    }

    func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        cancelRetry()
        for registration in observerRegistrations {
            registration.center.removeObserver(registration.token)
        }
        observerRegistrations.removeAll()
    }

    func setEventHandler(_ handler: @escaping EventHandler) {
        onEvent = handler
    }

    func syncBaselineMonitors(_ monitors: [Monitor]) {
        guard Monitor.isUsableConfiguration(monitors) else { return }
        updatePreviousMonitors(monitors)
    }

    func scheduleUnusableSampleRetry() {
        scheduleRetryIfNeeded()
    }

    func setRetrySleeperForTests(_ sleeper: @escaping @MainActor (Duration) async throws -> Void) {
        retrySleeper = sleeper
    }

    var isRetryPendingForTests: Bool {
        retryTask != nil
    }

    private func resampleAfterSystemTransition() {
        ScreenCoordinateSpace.invalidateCache()
        debouncedScreenChange()
    }

    private func debouncedScreenChange() {
        debounceTask?.cancel()
        cancelRetry()

        debounceTask = Task {
            try? await Task.sleep(nanoseconds: debounceInterval)
            guard !Task.isCancelled else { return }
            ScreenCoordinateSpace.invalidateCache()
            sampleNow()
        }
    }

    func sampleNow() {
        let currentMonitors = monitorSampler()
        guard Monitor.isUsableConfiguration(currentMonitors) else {
            scheduleRetryIfNeeded()
            return
        }
        cancelRetry()
        let currentById = Dictionary(uniqueKeysWithValues: currentMonitors.map { ($0.id, $0) })
        let currentIds = Set(currentById.keys)
        let previousIds = Set(previousMonitors.keys)

        let disconnectedIds = previousIds.subtracting(currentIds)
        for monitorId in disconnectedIds {
            onEvent?(.disconnected(monitorId))
        }

        let connectedIds = currentIds.subtracting(previousIds)
        for monitorId in connectedIds {
            if let monitor = currentById[monitorId] {
                onEvent?(.connected(monitor))
            }
        }

        let existingIds = currentIds.intersection(previousIds)
        for monitorId in existingIds {
            guard let current = currentById[monitorId],
                  let previous = previousMonitors[monitorId] else { continue }

            if Self.requiresReconfiguration(previous: previous, current: current) {
                onEvent?(.reconfigured(current))
            }
        }

        updatePreviousMonitors(currentMonitors)
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
    }

    private func scheduleRetryIfNeeded() {
        guard retryTask == nil, retryAttempt < Self.unusableSampleRetryDelays.count else { return }
        let delay = Self.unusableSampleRetryDelays[retryAttempt]
        retryAttempt += 1
        retryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.retrySleeper(delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.retryTask = nil
            ScreenCoordinateSpace.invalidateCache()
            self.sampleNow()
        }
    }

    static func requiresReconfiguration(previous: Monitor, current: Monitor) -> Bool {
        previous != current
    }

    private func updatePreviousMonitors(_ monitors: [Monitor]) {
        previousMonitors = Dictionary(uniqueKeysWithValues: monitors.map { ($0.id, $0) })
    }
}

extension Notification.Name {
    static let screenSafeApertureDidChange = Notification.Name("_NSScreenDidChangeSafeApertureNotification")
}
