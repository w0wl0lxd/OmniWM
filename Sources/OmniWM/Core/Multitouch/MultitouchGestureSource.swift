// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreHID
import Foundation
import IOKit
import os

@MainActor
final class MultitouchGestureSource {
    enum EpisodeReplacementState {
        case notRequested
        case pending
        case completed
    }

    struct BelowThresholdSample {
        let contactSession: MultitouchContactSession?
        let timestamp: TimeInterval
    }

    static var currentBelowThresholdSample: BelowThresholdSample?

    static func belowThresholdTimestamp(for contactSession: MultitouchContactSession?) -> TimeInterval? {
        guard let sample = currentBelowThresholdSample, sample.contactSession == contactSession else { return nil }
        return sample.timestamp
    }

    var onSnapshot: ((MouseEventHandler.GestureEventSnapshot) -> Void)?
    var onSourceWillReplace: (() -> Void)?
    var onContactSessions: ((MultitouchContactSessions) -> Void)?

    private static var nextRegistrationGeneration: UInt = 0
    private let operations: LifecycleOperations?
    let topologyMonitor: MultitouchTopologyMonitor
    private let coalescingDelay: Duration
    private let wakeSettlingDelay: Duration
    let retryDelays: [Duration]
    nonisolated let rawFrameMailbox = MultitouchFrameMailbox()

    let devices: MultitouchDeviceRegistration
    var activeGeneration: UInt = 0
    var previousActiveCount = 0
    var activeContactSession: MultitouchContactSession?
    var revalidationTask: Task<Void, Never>?
    var episodeActive = false
    var episodeReasons: Set<RevalidationReason> = []
    var episodeBaselineDeviceIds: Set<UInt64> = []
    var retryEpisode: UInt64 = 0
    var retryAttempt = 0
    var nextRetryDelay: Duration?
    var retryExhausted = false
    var wakeSettlingArmed = false
    var episodeReplacementState: EpisodeReplacementState = .notRequested
    var revalidationSchedule: UInt64 = 0

    var state: LifecycleState = .stopped
    var lastTopologySignal: TopologySignal?
    var lastEnumeration: MultitouchBinding.EnumerationOutcome?
    var lastRawCallbackTimestamp: Double?
    var lastRawCallbackGeneration: UInt?
    var lastAcceptedCallbackTimestamp: Double?
    var lastAcceptedCallbackGeneration: UInt?

    init() {
        let operations = MultitouchBinding().map(LifecycleOperations.init(binding:))
        self.operations = operations
        devices = MultitouchDeviceRegistration(operations: operations, callback: Self.contactCallback)
        coalescingDelay = .milliseconds(100)
        wakeSettlingDelay = .seconds(1)
        let retryDelays: [Duration] = [
            .milliseconds(250),
            .milliseconds(500),
            .seconds(1),
            .seconds(2),
            .seconds(4),
            .seconds(8)
        ]
        self.retryDelays = retryDelays
        topologyMonitor = MultitouchTopologyMonitor(
            operations: MultitouchTopologyMonitor.liveOperations,
            retryDelays: retryDelays
        )
    }

    init(
        operations: LifecycleOperations?,
        topologyMonitoringEnabled: Bool = false,
        topologyMonitoringOperations: TopologyMonitoringOperations? = nil,
        coalescingDelay: Duration = .milliseconds(100),
        wakeSettlingDelay: Duration = .seconds(1),
        retryDelays: [Duration] = [
            .milliseconds(250),
            .milliseconds(500),
            .seconds(1),
            .seconds(2),
            .seconds(4),
            .seconds(8)
        ]
    ) {
        self.operations = operations
        devices = MultitouchDeviceRegistration(operations: operations, callback: Self.contactCallback)
        topologyMonitor = MultitouchTopologyMonitor(
            operations: topologyMonitoringEnabled
                ? topologyMonitoringOperations ?? MultitouchTopologyMonitor.liveOperations
                : nil,
            retryDelays: retryDelays
        )
        self.coalescingDelay = coalescingDelay
        self.wakeSettlingDelay = wakeSettlingDelay
        self.retryDelays = retryDelays
    }

    deinit {
        revalidationTask?.cancel()
    }

    @discardableResult
    func startLifecycle() -> Bool {
        guard state == .stopped else { return MultitouchGestureSource.shared === self }
        if let current = MultitouchGestureSource.shared, current !== self {
            guard current.shutdown() else { return false }
        }
        MultitouchGestureSource.shared = self
        guard operations != nil else {
            state = .unavailable
            return true
        }
        state = .waiting
        topologyMonitor.start(source: self)
        requestRevalidation(.startup)
        return true
    }

    func suspendForSleep() {
        guard state != .stopped else { return }
        cancelRevalidation()
        topologyMonitor.cancel()
        topologyMonitor.finishStop()
        invalidateActiveGeneration()
        _ = teardownRegistrations(resetGestureState: true)
        state = .suspended
    }

    func requestRevalidation(_ reason: RevalidationReason) {
        guard operations != nil, state != .stopped, state != .unavailable else { return }
        guard state != .suspended || reason == .wake || reason == .unlock else { return }
        if state == .suspended, activeGeneration == 0 {
            state = .waiting
        }
        rearmTopologyMonitorIfNeeded(for: reason)
        beginRevalidationEpisodeIfNeeded()
        let introducedWakeSettling = recordRevalidationReason(reason)
        if shouldRescheduleForWakeSettling(introducedWakeSettling) {
            rescheduleRevalidation(after: wakeSettlingDelay, settlesWake: true)
            return
        }
        if shouldAccelerateRetry(for: reason) {
            rescheduleRevalidation(after: coalescingDelay)
            return
        }
        guard revalidationTask == nil else { return }
        let needsWakeSettling = episodeReasons.contains(.wake) || episodeReasons.contains(.unlock)
        scheduleRevalidation(
            after: needsWakeSettling ? wakeSettlingDelay : coalescingDelay,
            settlesWake: needsWakeSettling
        )
    }

    @discardableResult
    func shutdown() -> Bool {
        revalidationTask?.cancel()
        revalidationTask = nil
        revalidationSchedule &+= 1
        topologyMonitor.cancel()
        episodeActive = false
        episodeReasons.removeAll(keepingCapacity: false)
        episodeBaselineDeviceIds.removeAll(keepingCapacity: false)
        nextRetryDelay = nil
        retryExhausted = false
        wakeSettlingArmed = false
        episodeReplacementState = .notRequested
        invalidateActiveGeneration()
        let cleanedUp = teardownRegistrations(resetGestureState: true)
        topologyMonitor.finishStop()
        state = .stopped
        if cleanedUp, MultitouchGestureSource.shared === self {
            MultitouchGestureSource.shared = nil
        }
        return cleanedUp
    }

    func receiveTopologySignal(_ signal: TopologySignal) {
        lastTopologySignal = signal
        guard !shouldIgnoreKnownRunningArrival(signal) else { return }
        requestRevalidation(signal.kind == .arrival ? .arrival : .removal)
    }

    func scheduleRevalidation(after delay: Duration, settlesWake: Bool = false) {
        guard episodeActive, revalidationTask == nil, let operations else { return }
        nextRetryDelay = delay
        wakeSettlingArmed = settlesWake
        if activeGeneration == 0 {
            state = retryAttempt == 0 ? .waiting : .retrying
        }
        let episode = retryEpisode
        revalidationSchedule &+= 1
        let schedule = revalidationSchedule
        revalidationTask = Task { @MainActor [weak self] in
            do {
                try await operations.sleep(delay)
            } catch {
                guard let self else { return }
                handleRevalidationWaitFailure(schedule: schedule)
                return
            }
            guard !Task.isCancelled,
                  let self,
                  episodeActive,
                  retryEpisode == episode,
                  revalidationSchedule == schedule
            else { return }
            revalidationTask = nil
            nextRetryDelay = nil
            wakeSettlingArmed = false
            retryAttempt += 1
            if activeGeneration == 0 {
                state = .enumerating
            }
            if revalidate() {
                finishRevalidation()
                return
            }
            guard retryAttempt <= retryDelays.count else {
                episodeActive = false
                wakeSettlingArmed = false
                retryExhausted = true
                episodeReplacementState = .notRequested
                state = activeGeneration == 0 ? .exhausted : .running
                return
            }
            scheduleRevalidation(after: retryDelays[retryAttempt - 1])
        }
    }

    private func handleRevalidationWaitFailure(schedule: UInt64) {
        guard revalidationSchedule == schedule else { return }
        revalidationTask = nil
        nextRetryDelay = nil
        wakeSettlingArmed = false
        if !Task.isCancelled {
            episodeActive = false
            retryExhausted = true
            episodeReplacementState = .notRequested
            state = activeGeneration == 0 ? .exhausted : .running
        }
    }

    private func revalidate() -> Bool {
        guard let operations else { return false }
        if activeGeneration == 0, !devices.isEmpty {
            guard teardownRegistrations(resetGestureState: false) else { return false }
        }

        let enumeration = operations.enumerate()
        lastEnumeration = enumeration.outcome
        guard case .success = enumeration.outcome, !enumeration.devices.isEmpty else {
            invalidateActiveGeneration()
            _ = teardownRegistrations(resetGestureState: true)
            return false
        }

        let discoveredIds = Set(enumeration.devices.map(\.registryId))
        let registeredIds = devices.registryIds
        let forceReplacement = episodeReplacementState == .pending
        let awaitingTopologyChange = episodeReasons.contains(.arrival) || episodeReasons.contains(.removal)
        let topologyConverged = !awaitingTopologyChange || discoveredIds != episodeBaselineDeviceIds
        if activeGeneration != 0, discoveredIds == registeredIds, !forceReplacement {
            let allRunning = devices.allRunning()
            if allRunning {
                state = .running
                return topologyConverged
            }
        }

        invalidateActiveGeneration()
        guard teardownRegistrations(resetGestureState: true) else { return false }
        guard register(enumeration: enumeration) else { return false }
        return topologyConverged
    }
}

extension MultitouchGestureSource {
    private func finishRevalidation() {
        episodeActive = false
        retryAttempt = 0
        nextRetryDelay = nil
        retryExhausted = false
        wakeSettlingArmed = false
        episodeReplacementState = .notRequested
    }

    private func cancelRevalidation() {
        revalidationTask?.cancel()
        revalidationTask = nil
        revalidationSchedule &+= 1
        episodeActive = false
        episodeReasons.removeAll(keepingCapacity: true)
        episodeBaselineDeviceIds.removeAll(keepingCapacity: true)
        retryAttempt = 0
        nextRetryDelay = nil
        retryExhausted = false
        wakeSettlingArmed = false
        episodeReplacementState = .notRequested
    }
}

extension MultitouchGestureSource {
    private final class WeakSharedRoute: @unchecked Sendable {
        weak var source: MultitouchGestureSource?
    }

    private nonisolated static let sharedRoute = OSAllocatedUnfairLock(initialState: WeakSharedRoute())

    nonisolated static var shared: MultitouchGestureSource? {
        get { sharedRoute.withLock { $0.source } }
        set { sharedRoute.withLock { $0.source = newValue } }
    }

    private static let contactCallback: MultitouchBinding.ContactCallback = { _, fingers, count, timestamp, _, refcon in
        let token = RegistrationToken(bitPattern: refcon.map(UInt.init(bitPattern:)) ?? 0)
        let frame = MultitouchPalmFilters.capture(fingers: fingers, count: count, timestamp: timestamp, token: token)
        guard let source = MultitouchGestureSource.shared else { return 0 }
        source.enqueueRawFrame(frame, token: token)
        return 0
    }

    private nonisolated func enqueueRawFrame(_ frame: RawFrame, token: RegistrationToken) {
        guard rawFrameMailbox.offer(frame, generation: token.generation, slot: token.slot) else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.drainRawFrameMailbox()
            }
        }
    }
}

extension MultitouchGestureSource {
    private static func allocateRegistrationGeneration() -> UInt {
        repeat {
            nextRegistrationGeneration &+= 1
        } while nextRegistrationGeneration == 0
        return nextRegistrationGeneration
    }

    private func register(enumeration: MultitouchBinding.Enumeration) -> Bool {
        let generation = Self.allocateRegistrationGeneration()
        rawFrameMailbox.activate(generation: generation)
        guard devices.register(enumeration: enumeration, generation: generation) else {
            rawFrameMailbox.invalidate()
            return false
        }
        activeGeneration = generation
        if episodeReplacementState == .pending { episodeReplacementState = .completed }
        state = .running
        recordTraceSnapshot()
        return true
    }

    private func teardownRegistrations(resetGestureState: Bool) -> Bool {
        if resetGestureState, !devices.isEmpty || previousActiveCount > 0 {
            onSourceWillReplace?()
            previousActiveCount = 0
            activeContactSession = nil
        }
        return devices.teardown()
    }

    private func invalidateActiveGeneration() {
        activeGeneration = 0
        rawFrameMailbox.invalidate()
    }

    private func rearmTopologyMonitorIfNeeded(for reason: RevalidationReason) {
        guard reason == .startup || reason == .wake || reason == .unlock else { return }
        if topologyMonitor.topologyObserverState == .exhausted
            || topologyMonitor.topologyObserverState == .stopped
        {
            topologyMonitor.start(source: self)
        }
    }

    private func beginRevalidationEpisodeIfNeeded() {
        guard !episodeActive else { return }
        episodeActive = true
        episodeReasons.removeAll(keepingCapacity: true)
        episodeBaselineDeviceIds = devices.registryIds
        retryEpisode &+= 1
        retryAttempt = 0
        retryExhausted = false
        episodeReplacementState = .notRequested
    }

    private func recordRevalidationReason(_ reason: RevalidationReason) -> Bool {
        let isWakeOrUnlock = reason == .wake || reason == .unlock
        let hadWakeOrUnlock = episodeReasons.contains(.wake) || episodeReasons.contains(.unlock)
        episodeReasons.insert(reason)
        if isWakeOrUnlock || reason == .arrival || reason == .removal,
           episodeReplacementState == .notRequested
        {
            episodeReplacementState = .pending
        }
        return isWakeOrUnlock && !hadWakeOrUnlock
    }

    private func shouldRescheduleForWakeSettling(_ introducedWakeSettling: Bool) -> Bool {
        introducedWakeSettling && retryAttempt == 0 && revalidationTask != nil && !wakeSettlingArmed
    }

    private func shouldAccelerateRetry(for reason: RevalidationReason) -> Bool {
        guard reason == .arrival || reason == .removal,
              revalidationTask != nil,
              !wakeSettlingArmed,
              let nextRetryDelay
        else { return false }
        return nextRetryDelay > coalescingDelay
    }

    private func rescheduleRevalidation(after delay: Duration, settlesWake: Bool = false) {
        revalidationTask?.cancel()
        revalidationTask = nil
        scheduleRevalidation(after: delay, settlesWake: settlesWake)
    }

    var canAcceptTopologySignal: Bool {
        operations != nil && state != .stopped && state != .unavailable && state != .suspended
    }

    private func shouldIgnoreKnownRunningArrival(_ signal: TopologySignal) -> Bool {
        guard signal.kind == .arrival,
              let hidId = signal.hidDeviceId,
              state == .running,
              !episodeActive || (!episodeReasons.contains(.arrival) && !episodeReasons.contains(.removal)),
              devices.registeredHIDDeviceIds.contains(hidId)
        else { return false }
        return devices.allRunning()
    }
}
