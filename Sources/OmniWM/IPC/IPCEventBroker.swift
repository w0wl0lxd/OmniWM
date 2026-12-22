// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

struct IPCEventStreamRegistration: Sendable {
    let channel: IPCSubscriptionChannel
    let id: UUID
    let stream: AsyncStream<IPCEventEnvelope>
}

struct IPCEventDemandState: Equatable, Sendable {
    let hasSubscribers: Bool
    let epoch: UInt64
}

final class IPCEventDemandTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var registrations: [IPCSubscriptionChannel: Set<UUID>] = [:]
    private var epochs: [IPCSubscriptionChannel: UInt64] = [:]

    func insert(_ id: UUID, for channel: IPCSubscriptionChannel) {
        lock.lock()
        var active = registrations[channel] ?? []
        let wasEmpty = active.isEmpty
        let inserted = active.insert(id).inserted
        registrations[channel] = active
        if wasEmpty, inserted {
            epochs[channel, default: 0] &+= 1
        }
        lock.unlock()
    }

    func remove(_ id: UUID, from channel: IPCSubscriptionChannel) {
        lock.lock()
        if var active = registrations[channel], active.remove(id) != nil {
            if active.isEmpty {
                registrations.removeValue(forKey: channel)
                epochs[channel, default: 0] &+= 1
            } else {
                registrations[channel] = active
            }
        }
        lock.unlock()
    }

    func hasSubscribers(for channel: IPCSubscriptionChannel) -> Bool {
        state(for: channel).hasSubscribers
    }

    func state(for channel: IPCSubscriptionChannel) -> IPCEventDemandState {
        lock.lock()
        let hasSubscribers = !(registrations[channel]?.isEmpty ?? true)
        let epoch = epochs[channel, default: 0]
        lock.unlock()
        return IPCEventDemandState(hasSubscribers: hasSubscribers, epoch: epoch)
    }

    func reset() {
        lock.lock()
        for channel in registrations.keys {
            epochs[channel, default: 0] &+= 1
        }
        registrations.removeAll()
        lock.unlock()
    }
}

actor IPCEventBroker {
    private var continuations: [IPCSubscriptionChannel: [UUID: AsyncStream<IPCEventEnvelope>.Continuation]] = [:]
    private var lastPublishedSequences: [IPCSubscriptionChannel: UInt64] = [:]
    private let demandTracker: IPCEventDemandTracker

    init(demandTracker: IPCEventDemandTracker = IPCEventDemandTracker()) {
        self.demandTracker = demandTracker
    }

    func registerStream(for channel: IPCSubscriptionChannel) -> IPCEventStreamRegistration {
        let id = UUID()
        let demandTracker = demandTracker
        demandTracker.insert(id, for: channel)
        var capturedContinuation: AsyncStream<IPCEventEnvelope>.Continuation?
        let stream = AsyncStream<IPCEventEnvelope>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            capturedContinuation = continuation
            continuation.onTermination = { [weak self] _ in
                demandTracker.remove(id, from: channel)
                Task {
                    await self?.removeContinuation(id: id, from: channel)
                }
            }
        }

        if let capturedContinuation {
            continuations[channel, default: [:]][id] = capturedContinuation
        } else {
            demandTracker.remove(id, from: channel)
        }
        return IPCEventStreamRegistration(channel: channel, id: id, stream: stream)
    }

    func stream(for channel: IPCSubscriptionChannel) -> AsyncStream<IPCEventEnvelope> {
        registerStream(for: channel).stream
    }

    func publish(_ event: IPCEventEnvelope, sequence: UInt64? = nil) {
        if let sequence {
            if let lastSequence = lastPublishedSequences[event.channel], sequence <= lastSequence {
                return
            }
            lastPublishedSequences[event.channel] = sequence
        }
        guard let currentContinuations = continuations[event.channel]?.values else { return }
        for continuation in currentContinuations {
            continuation.yield(event)
        }
    }

    func removeStream(id: UUID, from channel: IPCSubscriptionChannel) {
        removeContinuation(id: id, from: channel)
    }

    func finishAll() {
        let currentContinuations = continuations.values.flatMap(\.values)
        continuations.removeAll()
        lastPublishedSequences.removeAll()
        demandTracker.reset()
        for continuation in currentContinuations {
            continuation.finish()
        }
    }

    nonisolated func releaseDemand(for registration: IPCEventStreamRegistration) {
        demandTracker.remove(registration.id, from: registration.channel)
    }

    nonisolated func demandState(for channel: IPCSubscriptionChannel) -> IPCEventDemandState {
        demandTracker.state(for: channel)
    }

    nonisolated func hasSubscribers(for channel: IPCSubscriptionChannel) -> Bool {
        demandTracker.hasSubscribers(for: channel)
    }

    private func removeContinuation(id: UUID, from channel: IPCSubscriptionChannel) {
        demandTracker.remove(id, from: channel)
        guard let continuation = continuations[channel]?.removeValue(forKey: id) else { return }
        if continuations[channel]?.isEmpty == true {
            continuations.removeValue(forKey: channel)
        }
        continuation.finish()
    }
}
