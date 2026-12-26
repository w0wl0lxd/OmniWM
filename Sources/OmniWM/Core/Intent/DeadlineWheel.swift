// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
final class DeadlineWheel {
    private struct Entry {
        let intentId: IntentID
        let deadline: ContinuousClock.Instant
        let generation: UInt64
    }

    var clock: () -> ContinuousClock.Instant = { ContinuousClock().now }
    var sleepUntil: @MainActor (ContinuousClock.Instant) async throws -> Void = { deadline in
        try await Task.sleep(until: deadline, clock: .continuous)
    }

    private weak var intake: EventIntake?
    private var entries: [Entry] = []
    private var currentGenerationByIntentId: [IntentID: UInt64] = [:]
    private var nextGeneration: UInt64 = 0
    private var timerTask: Task<Void, Never>?
    private var armedDeadline: ContinuousClock.Instant?
    private var timerTaskToken: UInt64 = 0

    // Intent IDs and timer generations are local to one controller.
    init(intake: EventIntake? = EventIntake.active) {
        self.intake = intake
    }

    @discardableResult
    func schedule(intentId: IntentID, after duration: Duration) -> UInt64 {
        let clampedDuration = duration < .zero ? .zero : duration
        return schedule(intentId: intentId, deadline: clock().advanced(by: clampedDuration))
    }

    @discardableResult
    func schedule(intentId: IntentID, deadline: ContinuousClock.Instant) -> UInt64 {
        nextGeneration &+= 1
        let generation = nextGeneration
        entries.removeAll { $0.intentId == intentId }
        let insertionIndex = entries.firstIndex { $0.deadline > deadline } ?? entries.endIndex
        entries.insert(
            Entry(intentId: intentId, deadline: deadline, generation: generation),
            at: insertionIndex
        )
        currentGenerationByIntentId[intentId] = generation
        rearm()
        return generation
    }

    func cancel(intentId: IntentID) {
        let removedEntry = entries.firstIndex { $0.intentId == intentId }
        if let removedEntry {
            entries.remove(at: removedEntry)
        }
        currentGenerationByIntentId.removeValue(forKey: intentId)
        if removedEntry == 0 {
            rearm()
        }
    }

    func consumeExpiration(intentId: IntentID, generation: UInt64) -> Bool {
        guard currentGenerationByIntentId[intentId] == generation else { return false }
        currentGenerationByIntentId.removeValue(forKey: intentId)
        return true
    }

    func stop() {
        entries.removeAll(keepingCapacity: false)
        currentGenerationByIntentId.removeAll(keepingCapacity: false)
        timerTask?.cancel()
        timerTask = nil
        armedDeadline = nil
        timerTaskToken &+= 1
    }

    func tick() {
        let now = clock()
        let dueEndIndex = entries.firstIndex { $0.deadline > now } ?? entries.endIndex
        guard dueEndIndex > 0 else {
            rearm()
            return
        }
        let due = Array(entries[..<dueEndIndex])
        entries.removeFirst(dueEndIndex)
        for entry in due where intake?.enqueue(
            .intentExpired(
                intentId: entry.intentId,
                deadlineGeneration: entry.generation
            )
        ) != true {
            if currentGenerationByIntentId[entry.intentId] == entry.generation {
                currentGenerationByIntentId.removeValue(forKey: entry.intentId)
            }
        }
        rearm()
    }

    private func rearm() {
        guard let next = entries.first else {
            timerTask?.cancel()
            timerTask = nil
            armedDeadline = nil
            timerTaskToken &+= 1
            return
        }
        if let armedDeadline, armedDeadline == next.deadline, timerTask != nil {
            return
        }
        timerTask?.cancel()
        timerTaskToken &+= 1
        let taskToken = timerTaskToken
        armedDeadline = next.deadline
        timerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await sleepUntil(next.deadline)
            } catch {
                if timerTaskToken == taskToken {
                    timerTask = nil
                    armedDeadline = nil
                }
                return
            }
            guard !Task.isCancelled, timerTaskToken == taskToken else { return }
            timerTask = nil
            armedDeadline = nil
            tick()
        }
    }
}
