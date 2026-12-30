// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import os

extension MultitouchGestureSource {
    func diagnosticsSnapshot() -> DiagnosticsSnapshot {
        DiagnosticsSnapshot(
            state: state,
            activeGeneration: activeGeneration == 0 ? nil : activeGeneration,
            registeredDeviceCount: devices.registeredCount,
            lastEnumeration: lastEnumeration,
            lastRegister: devices.lastRegister,
            lastStart: devices.lastStart,
            lastRunningCheck: devices.lastRunningCheck,
            lastStop: devices.lastStop,
            lastUnregister: devices.lastUnregister,
            retryReasons: episodeReasons.sorted { $0.rawValue < $1.rawValue },
            retryEpisode: retryEpisode,
            retryAttempt: retryAttempt,
            maximumAttempts: retryDelays.count + 1,
            nextRetryDelay: nextRetryDelay,
            retryExhausted: retryExhausted,
            topologyObserverState: topologyMonitor.topologyObserverState,
            lastTopologySignal: lastTopologySignal,
            lastRawCallbackTimestamp: lastRawCallbackTimestamp,
            lastRawCallbackGeneration: lastRawCallbackGeneration,
            lastAcceptedCallbackTimestamp: lastAcceptedCallbackTimestamp,
            lastAcceptedCallbackGeneration: lastAcceptedCallbackGeneration
        )
    }

    nonisolated func beginPerformanceCapture() {
        rawFrameMailbox.beginPerformanceCapture()
    }

    func recordTraceSnapshot() {
        guard TrackpadScrollTrace.shared.isActive, activeGeneration != 0 else { return }
        devices.recordTraceSnapshot(generation: activeGeneration)
        rawFrameMailbox.recordTraceSnapshot(slotCount: devices.registeredCount)
    }

    nonisolated func performanceSnapshot() -> MultitouchFrameMailbox.PerformanceSnapshot? {
        rawFrameMailbox.performanceSnapshot()
    }

    nonisolated func endPerformanceCapture() -> MultitouchFrameMailbox.PerformanceSnapshot? {
        rawFrameMailbox.endPerformanceCapture()
    }

    func handleRawFrame(
        _ frame: RawFrame,
        generation: UInt,
        location: CGPoint,
        terminalPhase: NSEvent.Phase = .ended,
        contactSession: MultitouchContactSession? = nil,
        isNewGesture: Bool = false,
        lastBelowThreshold: CGPoint? = nil
    ) {
        lastRawCallbackTimestamp = frame.timestamp
        lastRawCallbackGeneration = generation
        guard state == .running, generation != 0, generation == activeGeneration else { return }
        lastAcceptedCallbackTimestamp = frame.timestamp
        lastAcceptedCallbackGeneration = generation
        if previousActiveCount > 0, isNewGesture || isFromAnotherContactSession(contactSession) {
            let missedLift = Self.liftSnapshot(
                .cancelled,
                location: location,
                timestamp: frame.timestamp,
                contactSession: activeContactSession
            )
            previousActiveCount = 0
            activeContactSession = nil
            deliver(missedLift)
        }
        let result = Self.makeSnapshot(
            frame: frame,
            location: location,
            previousActiveCount: previousActiveCount,
            terminalPhase: terminalPhase,
            contactSession: contactSession
        )
        previousActiveCount = result.activeCount
        activeContactSession = result.activeCount > 0 ? contactSession : nil
        if var snapshot = result.snapshot {
            snapshot.lastBelowThreshold = lastBelowThreshold
            deliver(snapshot)
        }
    }

    private func isFromAnotherContactSession(_ contactSession: MultitouchContactSession?) -> Bool {
        guard let activeContactSession, let contactSession else { return false }
        return activeContactSession != contactSession
    }

    private func deliver(_ snapshot: MouseEventHandler.GestureEventSnapshot) {
        var snapshot = snapshot
        snapshot.surfaceAspectRatio = snapshot.contactSession.map { devices.surfaceAspectRatio(at: $0.slot) } ?? 1
        onSnapshot?(snapshot)
    }

    func hasSender(_ senderId: UInt64) -> Bool {
        state == .running && devices.hasSender(senderId)
    }

    func drainRawFrameMailbox(location: CGPoint? = nil) {
        let batch = rawFrameMailbox.take()
        defer { rawFrameMailbox.recycle(batch.deliveries) }
        guard state == .running, activeGeneration != 0,
              batch.contacts.generation == activeGeneration
        else { return }
        if batch.contactsChanged {
            onContactSessions?(batch.contacts)
        }
        guard !batch.deliveries.isEmpty else { return }
        let cursorLocation: CGPoint
        if let location {
            cursorLocation = location
        } else {
            cursorLocation = NSEvent.mouseLocation
            rawFrameMailbox.recordCursorSample()
        }
        for delivery in batch.deliveries {
            guard delivery.generation == activeGeneration else { continue }
            let contactSession = MultitouchContactSession(
                generation: delivery.generation,
                slot: delivery.slot,
                session: delivery.contactSession,
                senderId: devices.senderId(at: delivery.slot)
            )
            Self.currentBelowThresholdSample = delivery.lastBelowThreshold == nil
                ? nil
                : delivery.lastBelowThresholdTimestamp.map {
                    BelowThresholdSample(contactSession: contactSession, timestamp: $0)
                }
            defer { Self.currentBelowThresholdSample = nil }
            handleRawFrame(
                delivery.frame,
                generation: delivery.generation,
                location: cursorLocation,
                terminalPhase: delivery.kind == .cancelled ? .cancelled : .ended,
                contactSession: contactSession,
                isNewGesture: delivery.kind == .began,
                lastBelowThreshold: delivery.lastBelowThreshold
            )
        }
    }
}
