// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

extension AXManager {
    func applyFramesParallel(
        _ frames: [AXFrameApplicationTarget],
        terminalObserver: FrameApplicationTerminalObserver? = nil,
        verify: Bool = true
    ) {
        let writable = framesAllowedToWrite(frames)
        guard !writable.isEmpty else { return }
        applyWritableFramesParallel(
            writable,
            terminalObserver: terminalObserver,
            verify: verify
        )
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
        let skyLightByWindowId = Dictionary(
            deferredSkyLightPositions.map { ($0.token.windowId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let awaitedWindowIds = windowIds.filter(isAwaitingFrameWrite)
        guard !awaitedWindowIds.isEmpty else {
            let immediateWindowIds = Set(writable.map(\.windowId))
            let (flushedRequests, flushedSkyLightPositions) = extractDeferredParkEntries(
                for: immediateWindowIds
            )
            let requests = parkLedger.prepareParkFrameApplications(
                writable,
                currentFrame: frameLedger.lastAppliedFrame
            )
            let preparedWindowIds = Set(requests.map(\.windowId))
            let uniqueFlushedRequests = flushedRequests.filter {
                !preparedWindowIds.contains($0.windowId)
                    && parkLedger.pendingParkFrameRequest(for: $0.windowId)?.requestId == $0.requestId
            }
            let combinedRequests = requests + uniqueFlushedRequests
            let flushedSkyLightByWindowId = Dictionary(
                flushedSkyLightPositions.map { ($0.token.windowId, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            var skyLightToMove: [SkyLightPositionTarget] = []
            skyLightToMove.reserveCapacity(combinedRequests.count)
            var movedWindowIds: Set<Int> = []
            for request in combinedRequests {
                if let explicit = skyLightByWindowId[request.windowId] {
                    skyLightToMove.append(explicit)
                    movedWindowIds.insert(request.windowId)
                } else if let flushed = flushedSkyLightByWindowId[request.windowId] {
                    skyLightToMove.append(
                        SkyLightPositionTarget(token: flushed.token, frame: request.frame)
                    )
                    movedWindowIds.insert(request.windowId)
                }
            }
            for target in writable where !movedWindowIds.contains(target.windowId) {
                if let explicit = skyLightByWindowId[target.windowId] {
                    skyLightToMove.append(explicit)
                    movedWindowIds.insert(target.windowId)
                }
            }
            if !skyLightToMove.isEmpty {
                applyPositionsViaSkyLight(skyLightToMove, allowInactive: true, tracingPark: true)
            }
            dispatchParkFrameApplications(combinedRequests)
            return
        }

        var priorDeferredSkyLightByWindowId: [Int: SkyLightPositionTarget] = [:]
        for target in writable {
            if let deferred = deferredParkSkyLightPositionsByWindowId[target.windowId],
               deferred.requestId == parkLedger.pendingParkFrameRequest(for: target.windowId)?.requestId
            {
                priorDeferredSkyLightByWindowId[target.windowId] = deferred.target
            }
        }
        let requests = parkLedger.prepareParkFrameApplications(
            writable,
            currentFrame: frameLedger.lastAppliedFrame
        )
        for request in requests {
            if let position = skyLightByWindowId[request.windowId] {
                deferredParkSkyLightPositionsByWindowId[request.windowId] = (
                    requestId: request.requestId,
                    target: position
                )
            } else if let prior = priorDeferredSkyLightByWindowId[request.windowId] {
                deferredParkSkyLightPositionsByWindowId[request.windowId] = (
                    requestId: request.requestId,
                    target: SkyLightPositionTarget(token: prior.token, frame: request.frame)
                )
            } else {
                deferredParkSkyLightPositionsByWindowId.removeValue(forKey: request.windowId)
            }
        }
        for target in writable where skyLightByWindowId[target.windowId] != nil {
            if let pending = parkLedger.pendingParkFrameRequest(for: target.windowId),
               let position = skyLightByWindowId[target.windowId]
            {
                deferredParkSkyLightPositionsByWindowId[target.windowId] = (
                    requestId: pending.requestId,
                    target: position
                )
            }
        }
        deferredParkRequests.removeAll {
            parkLedger.pendingParkFrameRequest(for: $0.windowId)?.requestId != $0.requestId
        }
        deferredParkRequests += requests
        guard !deferredParkRequests.isEmpty else {
            deferredParkSkyLightPositionsByWindowId = [:]
            deferredParkAwaitedWindowIds = []
            deferredParkTimeout?.cancel()
            deferredParkTimeout = nil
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

    func releaseDeferredParkFrames(force: Bool = false) {
        deferredParkAwaitedWindowIds = deferredParkAwaitedWindowIds.filter(isAwaitingFrameWrite)
        guard force || deferredParkAwaitedWindowIds.isEmpty else { return }
        let requests = deferredParkRequests.filter {
            parkLedger.pendingParkFrameRequest(for: $0.windowId)?.requestId == $0.requestId
        }
        var skyLightTargets: [SkyLightPositionTarget] = []
        skyLightTargets.reserveCapacity(requests.count)
        for request in requests {
            if let deferred = deferredParkSkyLightPositionsByWindowId[request.windowId],
               deferred.requestId == request.requestId
            {
                skyLightTargets.append(deferred.target)
            }
        }
        deferredParkRequests = []
        deferredParkSkyLightPositionsByWindowId = [:]
        deferredParkAwaitedWindowIds = []
        deferredParkTimeout?.cancel()
        deferredParkTimeout = nil
        if !skyLightTargets.isEmpty {
            applyPositionsViaSkyLight(skyLightTargets, allowInactive: true, tracingPark: true)
        }
        dispatchParkFrameApplications(requests)
    }

    func pruneDeferredParkState() {
        guard !deferredParkRequests.isEmpty || !deferredParkSkyLightPositionsByWindowId.isEmpty else {
            return
        }
        deferredParkRequests.removeAll {
            parkLedger.pendingParkFrameRequest(for: $0.windowId)?.requestId != $0.requestId
        }
        deferredParkSkyLightPositionsByWindowId = deferredParkSkyLightPositionsByWindowId.filter { windowId, entry in
            parkLedger.pendingParkFrameRequest(for: windowId)?.requestId == entry.requestId
        }
        if deferredParkRequests.isEmpty {
            deferredParkSkyLightPositionsByWindowId = [:]
            deferredParkAwaitedWindowIds = []
            deferredParkTimeout?.cancel()
            deferredParkTimeout = nil
        }
    }

    private func extractDeferredParkEntries(
        for windowIds: Set<Int>
    ) -> (requests: [AXFrameApplicationRequest], skyLightPositions: [SkyLightPositionTarget]) {
        guard !deferredParkRequests.isEmpty, !windowIds.isEmpty else { return ([], []) }
        var extractedRequests: [AXFrameApplicationRequest] = []
        var remainingRequests: [AXFrameApplicationRequest] = []
        remainingRequests.reserveCapacity(deferredParkRequests.count)
        var extractedSkyLight: [SkyLightPositionTarget] = []

        for request in deferredParkRequests {
            let currentRequestId = parkLedger.pendingParkFrameRequest(for: request.windowId)?.requestId
            guard currentRequestId == request.requestId else {
                if currentRequestId == nil
                    || deferredParkSkyLightPositionsByWindowId[request.windowId]?.requestId == request.requestId
                {
                    deferredParkSkyLightPositionsByWindowId.removeValue(forKey: request.windowId)
                }
                continue
            }
            if windowIds.contains(request.windowId) {
                extractedRequests.append(request)
                if let deferred = deferredParkSkyLightPositionsByWindowId.removeValue(forKey: request.windowId),
                   deferred.requestId == request.requestId
                {
                    extractedSkyLight.append(deferred.target)
                }
            } else {
                remainingRequests.append(request)
            }
        }

        deferredParkRequests = remainingRequests
        if deferredParkRequests.isEmpty {
            deferredParkSkyLightPositionsByWindowId = [:]
            deferredParkAwaitedWindowIds = []
            deferredParkTimeout?.cancel()
            deferredParkTimeout = nil
        }
        return (extractedRequests, extractedSkyLight)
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
        dispatchParkFrameApplications(parkLedger.processParkFrameApplyResults(results) { [weak self] result in
            self?.onParkFrameApplyFailed?(result)
        })
    }

    private func dispatchParkFrameApplications(_ requests: [AXFrameApplicationRequest]) {
        guard !requests.isEmpty else { return }
        var requestsByPID: [pid_t: [AXFrameApplicationRequest]] = [:]
        requestsByPID.reserveCapacity(min(requests.count, 8))
        for request in requests {
            requestsByPID[request.pid, default: []].append(request)
        }

        for (pid, appFrames) in requestsByPID {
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
            context.setParkFramesBatch(appFrames) { [weak self] results in
                self?.handleParkFrameApplyResults(results)
            }
        }
    }
}
