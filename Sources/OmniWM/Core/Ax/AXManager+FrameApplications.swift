// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
#if OMNIWM_SCRIPT_ARC_AUDIT
    import ScriptARCCounters
#endif

extension AXManager {
    func applyFramesParallel(
        _ frames: [AXFrameApplicationTarget],
        terminalObserver: FrameApplicationTerminalObserver? = nil,
        verify: Bool = true
    ) {
        let writable: [AXFrameApplicationTarget]
        if let terminalObserver {
            var filtered: [AXFrameApplicationTarget] = []
            writable = filterFramesForApplication(frames, rejected: &filtered)
            if !writable.isEmpty {
                applyWritableFramesParallel(
                    writable,
                    terminalObserver: terminalObserver,
                    verify: verify
                )
            }
            for target in filtered {
                let currentFrameHint = frameLedger.lastAppliedFrame(for: target.windowId)
                terminalObserver(
                    AXFrameApplyResult(
                        requestId: 0,
                        pid: target.pid,
                        windowId: target.windowId,
                        expectedWindow: target.expectedWindow,
                        targetFrame: target.frame,
                        currentFrameHint: currentFrameHint,
                        writeResult: .skipped(
                            targetFrame: target.frame,
                            currentFrameHint: currentFrameHint,
                            failureReason: .suppressed,
                            components: target.components
                        ),
                        widthPresetGeneration: target.widthPresetGeneration
                    )
                )
            }
        } else {
            writable = framesAllowedToWrite(frames)
            guard !writable.isEmpty else { return }
            applyWritableFramesParallel(
                writable,
                terminalObserver: nil,
                verify: verify
            )
        }
    }

    func applyWritableFramesParallel(
        _ writable: [AXFrameApplicationTarget],
        terminalObserver: FrameApplicationTerminalObserver? = nil,
        verify: Bool
    ) {
        enqueueFrameApplications(
            writable,
            isRetry: false,
            verify: verify,
            terminalObserver: terminalObserver
        )
    }

    func applyClosingFrames(_ frames: [AXClosingFrameTarget]) {
        guard !frames.isEmpty else { return }
        var framesByPID: [pid_t: [AXClosingFrameTarget]] = [:]
        framesByPID.reserveCapacity(min(frames.count, 8))

        for frame in frames where !macOSHiddenAppPIDs.contains(frame.pid)
            && !isWindowNativeSuppressed(WindowToken(pid: frame.pid, windowId: frame.windowId))
        {
            framesByPID[frame.pid, default: []].append(frame)
        }

        for (pid, appFrames) in framesByPID {
            AppAXContextRegistry.contexts[pid]?.setClosingFramesBatch(appFrames)
        }
    }

    func applyParkFramesParallel(
        _ frames: [AXFrameApplicationTarget],
        afterFrameWritesOf windowIds: Set<Int> = [],
        deferredSkyLightPositions: [SkyLightPositionTarget] = []
    ) {
        let writable = framesAllowedToWrite(frames)
        guard !writable.isEmpty else { return }
        let positions = Dictionary(
            deferredSkyLightPositions.map { ($0.token.windowId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let awaitedWindowIds = windowIds.filter(isAwaitingFrameWrite)
        if awaitedWindowIds.isEmpty {
            applyParkFramesImmediately(writable, skyLightPositions: positions)
        } else {
            deferParkFrames(writable, awaiting: awaitedWindowIds, skyLightPositions: positions)
        }
    }

    private func applyParkFramesImmediately(
        _ writable: [AXFrameApplicationTarget],
        skyLightPositions: [Int: SkyLightPositionTarget]
    ) {
        guard !deferredParkRequests.isEmpty || !skyLightPositions.isEmpty else {
            dispatchParkFrameApplications(prepareParkFrameApplications(writable))
            return
        }
        // A target equal to a deferred park coalesces and yields no request, so the deferred one goes out here.
        let extracted = extractDeferredParkEntries(for: Set(writable.map(\.windowId)))
        let prepared = prepareParkFrameApplications(writable)
        let preparedWindowIds = Set(prepared.map(\.windowId))
        let requests = prepared + extracted.requests.filter {
            !preparedWindowIds.contains($0.windowId) && isPendingParkRequest($0.requestId, for: $0.windowId)
        }
        var positions = skyLightPositions
        for request in requests where positions[request.windowId] == nil {
            guard let deferred = extracted.skyLightPositions[request.windowId] else { continue }
            positions[request.windowId] = SkyLightPositionTarget(token: deferred.token, frame: request.frame)
        }
        let moves = writable.compactMap { positions.removeValue(forKey: $0.windowId) }
        if !moves.isEmpty {
            applyPositionsViaSkyLight(moves, allowInactive: true, tracingPark: true)
        }
        dispatchParkFrameApplications(requests)
    }

    private func deferParkFrames(
        _ writable: [AXFrameApplicationTarget],
        awaiting awaitedWindowIds: Set<Int>,
        skyLightPositions: [Int: SkyLightPositionTarget]
    ) {
        // A superseded park never ran its SkyLight move, so the replacement inherits it.
        pruneDeferredParkState()
        let priorPositions = deferredParkSkyLightPositionsByWindowId
        let requests = prepareParkFrameApplications(writable)
        for target in writable {
            deferredParkSkyLightPositionsByWindowId[target.windowId] = deferredSkyLightPosition(
                for: target.windowId,
                explicit: skyLightPositions[target.windowId],
                inheriting: priorPositions[target.windowId]?.target
            )
        }
        deferredParkRequests.removeAll { !isPendingParkRequest($0.requestId, for: $0.windowId) }
        deferredParkRequests += requests
        guard !deferredParkRequests.isEmpty else {
            clearDeferredParkState()
            return
        }
        deferredParkAwaitedWindowIds.formUnion(awaitedWindowIds)
        if deferredParkTimeout == nil {
            deferredParkTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                self?.releaseDeferredParkFrames(force: true)
            }
        }
    }

    private func deferredSkyLightPosition(
        for windowId: Int,
        explicit: SkyLightPositionTarget?,
        inheriting prior: SkyLightPositionTarget?
    ) -> (requestId: AXFrameRequestId, target: SkyLightPositionTarget)? {
        guard let pending = parkLedger.pendingParkFrameRequest(for: windowId) else { return nil }
        if let explicit { return (requestId: pending.requestId, target: explicit) }
        guard let prior else { return nil }
        return (
            requestId: pending.requestId,
            target: SkyLightPositionTarget(token: prior.token, frame: pending.frame)
        )
    }

    func releaseDeferredParkFrames(force: Bool = false) {
        pruneDeferredParkState()
        guard !deferredParkRequests.isEmpty else { return }
        deferredParkAwaitedWindowIds = deferredParkAwaitedWindowIds.filter(isAwaitingFrameWrite)
        guard force || deferredParkAwaitedWindowIds.isEmpty else { return }
        let requests = deferredParkRequests
        let moves = requests.compactMap { deferredParkSkyLightPositionsByWindowId[$0.windowId]?.target }
        clearDeferredParkState()
        if !moves.isEmpty {
            applyPositionsViaSkyLight(moves, allowInactive: true, tracingPark: true)
        }
        dispatchParkFrameApplications(requests)
    }

    func pruneDeferredParkState() {
        guard !deferredParkRequests.isEmpty else { return }
        deferredParkRequests.removeAll { !isPendingParkRequest($0.requestId, for: $0.windowId) }
        guard !deferredParkRequests.isEmpty else {
            clearDeferredParkState()
            return
        }
        deferredParkSkyLightPositionsByWindowId = deferredParkSkyLightPositionsByWindowId.filter {
            isPendingParkRequest($0.value.requestId, for: $0.key)
        }
    }

    func clearDeferredParkState() {
        deferredParkRequests = []
        deferredParkSkyLightPositionsByWindowId = [:]
        deferredParkAwaitedWindowIds = []
        deferredParkTimeout?.cancel()
        deferredParkTimeout = nil
    }

    private func extractDeferredParkEntries(
        for windowIds: Set<Int>
    ) -> (requests: [AXFrameApplicationRequest], skyLightPositions: [Int: SkyLightPositionTarget]) {
        pruneDeferredParkState()
        let extracted = deferredParkRequests.filter { windowIds.contains($0.windowId) }
        guard !extracted.isEmpty else { return ([], [:]) }
        var positions: [Int: SkyLightPositionTarget] = [:]
        for request in extracted {
            positions[request.windowId] = deferredParkSkyLightPositionsByWindowId
                .removeValue(forKey: request.windowId)?.target
        }
        deferredParkRequests.removeAll { windowIds.contains($0.windowId) }
        if deferredParkRequests.isEmpty { clearDeferredParkState() }
        return (extracted, positions)
    }

    private func isPendingParkRequest(_ requestId: AXFrameRequestId, for windowId: Int) -> Bool {
        parkLedger.pendingParkFrameRequest(for: windowId)?.requestId == requestId
    }

    private func filterFramesForApplication(
        _ frames: [AXFrameApplicationTarget],
        rejected: inout [AXFrameApplicationTarget]
    ) -> [AXFrameApplicationTarget] {
        let filterAllowed = needsFrameWriteFiltering
        let filterInactive = !inactiveWorkspaceWindowIds.isEmpty
        guard filterAllowed || filterInactive else { return frames }
        var writable: [AXFrameApplicationTarget] = []
        writable.reserveCapacity(frames.count)
        for target in frames {
            let allowed = (!filterAllowed || isFrameAllowedToWrite(target))
                && (!filterInactive || !inactiveWorkspaceWindowIds.contains(target.windowId))
            if allowed {
                writable.append(target)
            } else {
                rejectInWorkspaceFrameSettlements(target)
                rejected.append(target)
            }
        }
        return writable
    }

    private func framesAllowedToWrite(
        _ frames: [AXFrameApplicationTarget]
    ) -> [AXFrameApplicationTarget] {
        guard needsFrameWriteFiltering
        else { return frames }
        return frames.filter {
            let allowed = isFrameAllowedToWrite($0)
            if !allowed { rejectInWorkspaceFrameSettlements($0) }
            return allowed
        }
    }

    private func isFrameAllowedToWrite(_ target: AXFrameApplicationTarget) -> Bool {
        !macOSHiddenAppPIDs.contains(target.pid)
            && !isWindowNativeSuppressed(WindowToken(pid: target.pid, windowId: target.windowId))
            && !excludeFrameWriteForNativeTitleBarDrag(
                pid: target.pid,
                windowId: target.windowId
            )
    }

    func handleParkFrameApplyResults(_ results: [AXFrameApplyResult]) {
        for result in results {
            FrameApplyTrace.recordResult(result, lane: .park)
        }
        let retries = parkLedger.processParkFrameApplyResults(results) { [weak self] result in
            self?.onParkFrameApplyFailed?(result)
        }
        for (delay, requests) in Dictionary(grouping: retries, by: { parkLedger.parkRetryDelay(for: $0.windowId) }) {
            guard delay > .zero else {
                dispatchParkFrameApplications(requests)
                continue
            }
            Task { [weak self] in
                try? await Task.sleep(for: delay)
                self?.dispatchPendingParkRetries(requests)
            }
        }
    }

    private func dispatchPendingParkRetries(_ requests: [AXFrameApplicationRequest]) {
        dispatchParkFrameApplications(requests.filter { isPendingParkRequest($0.requestId, for: $0.windowId) })
    }

    private func dispatchParkFrameApplications(_ requests: [AXFrameApplicationRequest]) {
        guard !requests.isEmpty else { return }
        var requestsByPID: [pid_t: [AXFrameApplicationRequest]] = [:]
        requestsByPID.reserveCapacity(min(requests.count, 8))
        for request in requests {
            requestsByPID[request.pid, default: []].append(request)
        }

        for (pid, appFrames) in requestsByPID {
            #if OMNIWM_SCRIPT_ARC_AUDIT
                if script_arc_placement_frame_mailbox(UInt32(appFrames.count), true) { continue }
            #endif
            guard let context = AppAXContextRegistry.contexts[pid] else {
                handleParkFrameApplyResults(
                    appFrames.map {
                        AXFrameApplyResult(
                            requestId: $0.requestId,
                            pid: $0.pid,
                            windowId: $0.windowId,
                            expectedWindow: $0.expectedWindow,
                            targetFrame: $0.frame,
                            currentFrameHint: $0.currentFrameHint,
                            writeResult: .skipped(
                                targetFrame: $0.frame,
                                currentFrameHint: $0.currentFrameHint,
                                failureReason: .contextUnavailable
                            ),
                            traceRequestId: $0.traceRequestId
                        )
                    }
                )
                continue
            }
            noteBorderFrameWrites(appFrames, pid: pid)
            context.setParkFramesBatch(appFrames) { [weak self] results in
                self?.handleParkFrameApplyResults(results)
            }
        }
    }
}
