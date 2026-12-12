// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreHID
import Foundation
import IOKit
import os
import Synchronization

@MainActor
final class MultitouchTopologyMonitor {
    private typealias TopologyMonitoringOperations = MultitouchGestureSource.TopologyMonitoringOperations
    private let topologyMonitoringOperations: TopologyMonitoringOperations?
    private let retryDelays: [Duration]
    private var topologyTask: Task<Void, Never>?
    private var matchedDeviceIds: Set<UInt64> = []
    private(set) var topologyObserverState: MultitouchGestureSource.TopologyObserverState = .stopped

    init(operations: MultitouchGestureSource.TopologyMonitoringOperations?, retryDelays: [Duration]) {
        topologyMonitoringOperations = operations
        self.retryDelays = retryDelays
    }

    deinit {
        topologyTask?.cancel()
    }

    func cancel() {
        topologyTask?.cancel()
        topologyTask = nil
        matchedDeviceIds.removeAll(keepingCapacity: false)
    }

    func finishStop() {
        matchedDeviceIds.removeAll(keepingCapacity: false)
        topologyObserverState = .stopped
    }

    static let topologyCriteria = [
        HIDDeviceManager.DeviceMatchingCriteria(deviceUsages: [
            .digitizers(.touchPad),
            .digitizers(.multiplePointDigitizer)
        ])
    ]

    static var liveOperations: MultitouchGestureSource.TopologyMonitoringOperations {
        let manager = HIDDeviceManager()
        return TopologyMonitoringOperations(
            notifications: {
                let notifications = await manager.monitorNotifications(matchingCriteria: topologyCriteria)
                return topologySignals(from: notifications)
            },
            sleep: { try await Task.sleep(for: $0) }
        )
    }

    private static func topologySignals(
        from notifications: AsyncThrowingStream<HIDDeviceManager.Notification, any Error>
    ) -> TopologyMonitoringOperations.Notifications {
        TopologyMonitoringOperations.Notifications { continuation in
            let task = Task {
                do {
                    for try await notification in notifications {
                        switch notification {
                        case let .deviceMatched(reference):
                            continuation.yield(.arrival(reference.deviceID))
                        case let .deviceRemoved(reference):
                            continuation.yield(.removal(reference.deviceID))
                        @unknown default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func start(source: MultitouchGestureSource) {
        guard let topologyMonitoringOperations, topologyTask == nil else { return }
        matchedDeviceIds.removeAll(keepingCapacity: false)
        let observerRetryDelays = retryDelays
        topologyObserverState = .monitoring
        topologyTask = Task { @MainActor [weak self, weak source] in
            var failures = 0
            while !Task.isCancelled {
                self?.matchedDeviceIds.removeAll(keepingCapacity: false)
                let cancelled = await Self.consumeNotificationStream(
                    operations: topologyMonitoringOperations,
                    failures: &failures
                ) { [weak self, weak source] signal in
                    guard let self, let source else { return false }
                    topologyObserverState = .monitoring
                    guard source.canAcceptTopologySignal, shouldForward(signal) else { return true }
                    source.receiveTopologySignal(signal)
                    return true
                }
                self?.matchedDeviceIds.removeAll(keepingCapacity: false)
                guard !cancelled else { return }

                failures += 1
                guard let self, let source else { return }
                source.requestRevalidation(.observerRecovery)
                guard failures <= observerRetryDelays.count else {
                    topologyObserverState = .exhausted
                    topologyTask = nil
                    return
                }
                topologyObserverState = .retrying(failures)
                do {
                    try await topologyMonitoringOperations.sleep(observerRetryDelays[failures - 1])
                } catch {
                    return
                }
            }
        }
    }

    private static func consumeNotificationStream(
        operations: TopologyMonitoringOperations,
        failures: inout Int,
        handleSignal: @MainActor (MultitouchGestureSource.TopologySignal) -> Bool
    ) async -> Bool {
        do {
            let notifications = await operations.notifications()
            for try await signal in notifications {
                guard !Task.isCancelled else { return true }
                failures = 0
                guard handleSignal(signal) else { return true }
            }
            return Task.isCancelled
        } catch {
            return Task.isCancelled
        }
    }

    private func shouldForward(_ signal: MultitouchGestureSource.TopologySignal) -> Bool {
        guard let hidDeviceId = signal.hidDeviceId else { return true }
        switch signal.kind {
        case .arrival:
            return matchedDeviceIds.insert(hidDeviceId).inserted
        case .removal:
            matchedDeviceIds.remove(hidDeviceId)
            return true
        }
    }
}
