// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

struct IPCEventStreamRegistration: Sendable {
    let channel: IPCSubscriptionChannel
    let id: UUID
    let stream: AsyncStream<IPCEventEnvelope>
}

final class IPCEventDemandTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var registrations: [IPCSubscriptionChannel: Set<UUID>] = [:]
    private var epochs: [IPCSubscriptionChannel: Int] = [:]

    func insert(_ id: UUID, for channel: IPCSubscriptionChannel) {
        lock.lock()
        if registrations[channel] == nil {
            epochs[channel, default: 0] += 1
        }
        registrations[channel, default: []].insert(id)
        lock.unlock()
    }

    // Changes each time a channel goes from no subscribers to one, so a cached payload from an earlier
    // audience is never compared against a new subscriber that skipped the initial snapshot.
    func epoch(for channel: IPCSubscriptionChannel) -> Int {
        lock.lock()
        let result = epochs[channel] ?? 0
        lock.unlock()
        return result
    }

    // Removing the same registration again is a no-op, so an early release and the later stream teardown
    // never drop the demand of another subscriber.
    func remove(_ id: UUID, from channel: IPCSubscriptionChannel) {
        lock.lock()
        registrations[channel]?.remove(id)
        if registrations[channel]?.isEmpty == true {
            registrations.removeValue(forKey: channel)
        }
        lock.unlock()
    }

    func hasSubscribers(for channel: IPCSubscriptionChannel) -> Bool {
        lock.lock()
        let result = registrations[channel] != nil
        lock.unlock()
        return result
    }

    func reset() {
        lock.lock()
        registrations.removeAll()
        lock.unlock()
    }
}

actor IPCEventBroker {
    private var continuations: [IPCSubscriptionChannel: [UUID: AsyncStream<IPCEventEnvelope>.Continuation]] = [:]
    private let demandTracker: IPCEventDemandTracker
    private var isFinished = false

    init(demandTracker: IPCEventDemandTracker = IPCEventDemandTracker()) {
        self.demandTracker = demandTracker
    }

    func registerStream(for channel: IPCSubscriptionChannel) -> IPCEventStreamRegistration {
        let id = UUID()
        if isFinished {
            let stream = AsyncStream<IPCEventEnvelope> { continuation in
                continuation.finish()
            }
            return IPCEventStreamRegistration(channel: channel, id: id, stream: stream)
        }

        var capturedContinuation: AsyncStream<IPCEventEnvelope>.Continuation?
        let stream = AsyncStream<IPCEventEnvelope>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            capturedContinuation = continuation
            continuation.onTermination = { [weak self, demandTracker] _ in
                demandTracker.remove(id, from: channel)
                Task {
                    await self?.removeContinuation(id: id, from: channel)
                }
            }
        }

        if let capturedContinuation {
            continuations[channel, default: [:]][id] = capturedContinuation
            demandTracker.insert(id, for: channel)
        }
        return IPCEventStreamRegistration(channel: channel, id: id, stream: stream)
    }

    func stream(for channel: IPCSubscriptionChannel) -> AsyncStream<IPCEventEnvelope> {
        registerStream(for: channel).stream
    }

    func publish(_ event: IPCEventEnvelope) {
        guard let currentContinuations = continuations[event.channel]?.values else { return }
        for continuation in currentContinuations {
            continuation.yield(event)
        }
    }

    func removeStream(id: UUID, from channel: IPCSubscriptionChannel) {
        removeContinuation(id: id, from: channel)
    }

    func finishAll() {
        isFinished = true
        let currentContinuations = continuations.values.flatMap(\.values)
        continuations.removeAll()
        demandTracker.reset()
        for continuation in currentContinuations {
            continuation.finish()
        }
    }

    nonisolated func hasSubscribers(for channel: IPCSubscriptionChannel) -> Bool {
        demandTracker.hasSubscribers(for: channel)
    }

    // Drops the demand of a closing subscriber at once, before its stream is torn down asynchronously.
    nonisolated func releaseDemand(for registration: IPCEventStreamRegistration) {
        demandTracker.remove(registration.id, from: registration.channel)
    }

    nonisolated func subscriptionEpoch(for channel: IPCSubscriptionChannel) -> Int {
        demandTracker.epoch(for: channel)
    }

    private func removeContinuation(id: UUID, from channel: IPCSubscriptionChannel) {
        guard let continuation = continuations[channel]?.removeValue(forKey: id) else { return }
        demandTracker.remove(id, from: channel)
        if continuations[channel]?.isEmpty == true {
            continuations.removeValue(forKey: channel)
        }
        continuation.finish()
    }
}
