// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

@MainActor
final class AXFrameApplicationLedger {
    var appliedFrameStates = AXAppliedFrameHistory()
    var pendingFrameWrites: [Int: AXPendingFrameWrite] = [:]
    var recentFrameWriteFailures: [Int: AXRecentFrameWriteFailure] = [:]
    var retryBudgetByWindowId: [Int: AXFrameRetryBudget] = [:]
    var forceApplyWindowIds: Set<Int> = []
    var rekeyedWindowIds = AXFrameRekeyMap()
    let observers = AXFrameObserverRegistry()
    private var nextFrameApplicationRequestId: AXFrameRequestId = 1

    func forceApplyNextFrame(for windowId: Int) {
        appliedFrameStates.clearReversion(for: windowId)
        forceApplyWindowIds.insert(windowId)
    }

    func invalidateAppliedFrame(for windowId: Int) {
        appliedFrameStates.removeValue(forKey: windowId)
        recentFrameWriteFailures[windowId]?.isTerminalRefusal = false
    }

    func invalidateAllAppliedFrames() {
        appliedFrameStates.removeAll(keepingCapacity: true)
    }

    func lastAppliedFrame(for windowId: Int) -> CGRect? {
        appliedFrameStates[windowId]?.frame
    }

    func trustedVerifiedSize(for windowId: Int) -> CGSize? {
        appliedFrameStates[windowId]?.verifiedSize
    }

    func animationSize(for windowId: Int) -> CGSize? {
        let accepted = recentFrameWriteFailures[windowId] == nil ? appliedFrameStates.acceptedSize(for: windowId) : nil
        return trustedVerifiedSize(for: windowId) ?? accepted
    }

    func enforcedSizePlacement(for windowId: Int, targetFrame: CGRect) -> CGRect? {
        guard let clamp = recentFrameWriteFailures[windowId]?.enforcedSizeClamp(for: targetFrame) else {
            return nil
        }
        return CGRect(
            x: targetFrame.minX,
            y: targetFrame.maxY - clamp.height,
            width: clamp.width,
            height: clamp.height
        )
    }

    func recentFrameWriteFailure(for windowId: Int) -> AXFrameWriteFailureReason? {
        recentFrameWriteFailures[windowId]?.reason
    }

    func hasTerminalRefusal(for windowId: Int) -> Bool {
        recentFrameWriteFailures[windowId]?.isTerminalRefusal == true
    }

    func recheckDisplayClamp(for token: WindowToken, window: AXWindowRef, minimum: CGSize, display: CGSize) {
        recentFrameWriteFailures[token.windowId]?.recheckDisplayClamp(token.pid, window, minimum, display)
    }

    func recentFrameWriteFailureComponents(for windowId: Int) -> AXFrameComponents? {
        recentFrameWriteFailures[windowId]?.components
    }

    func hasPendingFrameWrite(for windowId: Int) -> Bool {
        pendingFrameWrites.index(forKey: windowId) != nil
    }

    func hasPendingWidthRecheck(for windowId: Int, generation: WidthPresetGeneration) -> Bool {
        pendingFrameWrites[windowId]?.widthPresetGeneration == generation
    }

    func pendingFrameWrite(for windowId: Int) -> CGRect? {
        pendingFrameWrites[windowId]?.frame
    }

    func stateDump() -> String {
        let windowIds = Set(appliedFrameStates.keys)
            .union(pendingFrameWrites.keys)
            .union(recentFrameWriteFailures.keys)
            .union(retryBudgetByWindowId.keys)
        guard !windowIds.isEmpty else { return "none" }
        return windowIds.sorted()
            .map { windowId in
                var parts = ["win=\(windowId)"]
                appliedFrameStates[windowId]?.appendStateDescription(to: &parts)
                pendingFrameWrites[windowId]?.appendStateDescription(to: &parts)
                recentFrameWriteFailures[windowId]?.appendStateDescription(to: &parts)
                if let retry = retryBudgetByWindowId[windowId] { parts.append("retryBudget=\(retry.remaining)") }
                return parts.joined(separator: " ")
            }
            .joined(separator: "\n")
    }

    func shouldSuppressFrameChangeRelayout(for windowId: Int, observedFrame: CGRect?) -> Bool {
        if hasPendingFrameWrite(for: windowId) { return true }
        return appliedFrameStates.shouldSuppressRelayout(for: windowId, observedFrame: observedFrame)
    }

    func frameObservationDisposition(for windowId: Int, observedFrame: CGRect) -> AXFrameObservationDisposition {
        if let pending = pendingFrameWrites[windowId]?.frame {
            return AXFrameObservationDisposition.matches(observedFrame, pending) ? .matchesOwnFrame : .pendingWrite
        }
        return appliedFrameStates.disposition(for: windowId, observedFrame: observedFrame)
    }

    func rekeyWindowState(oldWindowId: Int, newWindowId: Int) {
        guard oldWindowId != newWindowId else { return }
        rekeyedWindowIds.record(oldWindowId: oldWindowId, newWindowId: newWindowId)

        appliedFrameStates.rekey(from: oldWindowId, to: newWindowId)

        if var pending = pendingFrameWrites.removeValue(forKey: oldWindowId) {
            pending.expectedWindow = AXWindowRef(
                element: pending.expectedWindow.element,
                windowId: newWindowId
            )
            pendingFrameWrites[newWindowId] = pending
        }

        if var failure = recentFrameWriteFailures.removeValue(forKey: oldWindowId) {
            failure.expectedWindow = AXWindowRef(
                element: failure.expectedWindow.element,
                windowId: newWindowId
            )
            recentFrameWriteFailures[newWindowId] = failure
        }

        if let retryBudget = retryBudgetByWindowId.removeValue(forKey: oldWindowId) {
            retryBudgetByWindowId[newWindowId] = retryBudget
        }

        if forceApplyWindowIds.remove(oldWindowId) != nil {
            forceApplyWindowIds.insert(newWindowId)
        }

        observers.rekey(oldWindowId: oldWindowId, newWindowId: newWindowId)
        clearSettledRekeyMappings(to: newWindowId)
    }

    func confirmFrameWrite(for windowId: Int, frame: CGRect) {
        appliedFrameStates.adopt(frame, for: windowId)
        recentFrameWriteFailures.removeValue(forKey: windowId)
        retryBudgetByWindowId.removeValue(forKey: windowId)
        clearSettledRekeyMappings(to: windowId)
    }

    func removeWindowState(windowId: Int) -> [AXFrameTerminalDelivery] {
        let deliveries = cancelObserver(for: windowId)
        appliedFrameStates.removeValue(forKey: windowId)
        pendingFrameWrites.removeValue(forKey: windowId)
        recentFrameWriteFailures.removeValue(forKey: windowId)
        retryBudgetByWindowId.removeValue(forKey: windowId)
        forceApplyWindowIds.remove(windowId)
        rekeyedWindowIds.pruneRemovedWindow(windowId, hasUnsettledFrameState: hasUnsettledFrameState)
        return deliveries
    }

    func cancelFrameJob(windowId: Int) -> [AXFrameTerminalDelivery] {
        cancelFrameJob(pid: nil, windowId: windowId).deliveries
    }

    func cancelFrameJob(pid: pid_t, windowId: Int) -> AXFrameJobCancellationOutcome {
        cancelFrameJob(pid: Optional(pid), windowId: windowId)
    }

    private func cancelFrameJob(pid: pid_t?, windowId: Int) -> AXFrameJobCancellationOutcome {
        appliedFrameStates.clearReversion(for: windowId)
        let pending = pendingFrameWrites[windowId]
        let currentFrameHint = appliedFrameStates[windowId]?.frame
        let deliveries = cancelObserver(for: windowId)
        let terminalFailure = pid.flatMap { pid in
            pending?.cancelledResult(pid: pid, windowId: windowId, currentFrameHint: currentFrameHint)
        }
        pendingFrameWrites.removeValue(forKey: windowId)
        recentFrameWriteFailures.removeValue(forKey: windowId)
        retryBudgetByWindowId.removeValue(forKey: windowId)
        forceApplyWindowIds.remove(windowId)
        clearSettledRekeyMappings(to: windowId)
        return AXFrameJobCancellationOutcome(
            deliveries: deliveries,
            terminalFailure: terminalFailure
        )
    }

    func suppressFrameWrite(windowId: Int) -> [AXFrameTerminalDelivery] {
        let deliveries = cancelObserver(for: windowId)
        appliedFrameStates.removeValue(forKey: windowId)
        pendingFrameWrites.removeValue(forKey: windowId)
        recentFrameWriteFailures.removeValue(forKey: windowId)
        retryBudgetByWindowId.removeValue(forKey: windowId)
        forceApplyWindowIds.remove(windowId)
        clearSettledRekeyMappings(to: windowId)
        return deliveries
    }

    func resolvedWindowId(for windowId: Int) -> Int {
        rekeyedWindowIds.resolve(for: windowId)
    }

    func cancelAllPendingFrameState() -> [AXFrameTerminalDelivery] {
        appliedFrameStates.clearAllReversions()
        let deliveries = observers.cancelAll { windowId in
            pendingFrameWrites[windowId]?.frame ?? appliedFrameStates[windowId]?.frame
        }
        pendingFrameWrites.removeAll()
        recentFrameWriteFailures.removeAll()
        retryBudgetByWindowId.removeAll()
        forceApplyWindowIds.removeAll()
        rekeyedWindowIds.removeAll()

        return deliveries
    }

    func makeNextFrameApplicationRequestId() -> AXFrameRequestId {
        defer { nextFrameApplicationRequestId += 1 }
        return nextFrameApplicationRequestId
    }

    func cancelObserver(for windowId: Int) -> [AXFrameTerminalDelivery] {
        observers.cancel(
            for: windowId,
            currentFrameHint: pendingFrameWrites[windowId]?.frame ?? appliedFrameStates[windowId]?.frame
        )
    }

    func clearSettledRekeyMappings(to windowId: Int) {
        rekeyedWindowIds.clearSettled(to: windowId, hasUnsettledFrameState: hasUnsettledFrameState)
    }

    private func hasUnsettledFrameState(for windowId: Int) -> Bool {
        pendingFrameWrites[windowId] != nil
            || retryBudgetByWindowId[windowId] != nil
            || observers.requestId(for: windowId) != nil
    }
}
