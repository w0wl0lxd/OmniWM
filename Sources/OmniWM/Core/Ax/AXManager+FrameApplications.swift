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
        verify: Bool = true,
        animationDisplay: CGDirectDisplayID? = nil
    ) {
        let writable: [AXFrameApplicationTarget]
        if let terminalObserver {
            var filtered: [AXFrameApplicationTarget] = []
            writable = filterFramesForApplication(frames, rejected: &filtered)
            if !writable.isEmpty {
                applyWritableFramesParallel(
                    writable,
                    terminalObserver: terminalObserver,
                    verify: verify,
                    animationDisplay: animationDisplay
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
                verify: verify,
                animationDisplay: animationDisplay
            )
        }
    }

    func applyWritableFramesParallel(
        _ writable: [AXFrameApplicationTarget],
        terminalObserver: FrameApplicationTerminalObserver? = nil,
        verify: Bool,
        animationDisplay: CGDirectDisplayID? = nil
    ) {
        enqueueFrameApplications(
            writable,
            isRetry: false,
            verify: verify,
            terminalObserver: terminalObserver,
            animationDisplay: animationDisplay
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
        movingViaSkyLight movableIds: Set<Int>? = nil
    ) {
        let writable = framesAllowedToWrite(frames)
        guard !writable.isEmpty else { return }
        pruneDeferredParkState()
        var waiting = false
        for id in windowIds where isAwaitingFrameWrite(id) {
            deferredParkAwaitedWindowIds.insert(id)
            waiting = true
        }
        if waiting {
            deferParkFrames(writable, movingViaSkyLight: movableIds)
        } else {
            applyParkFramesImmediately(writable, movingViaSkyLight: movableIds)
        }
    }

    private func applyParkFramesImmediately(
        _ writable: [AXFrameApplicationTarget],
        movingViaSkyLight movableIds: Set<Int>?
    ) {
        guard !deferredParkRequests.isEmpty || movableIds?.isEmpty == false else {
            dispatchParkFrameApplications(prepareParkFrameApplications(writable))
            return
        }
        // A target equal to a deferred park coalesces and yields no request, so the deferred one goes out here.
        let extracted = extractDeferredParks(for: Set(writable.map(\.windowId)))
        var requests = prepareParkFrameApplications(writable)
        let preparedWindowIds = Set(requests.map(\.windowId))
        for item in extracted
            where !preparedWindowIds.contains(item.request.windowId) && isCurrentPark(item.request)
        {
            requests.append(item.request)
        }
        var movingIds = movableIds ?? []
        let requestedWindowIds = Set(requests.map(\.windowId))
        for item in extracted where item.moveViaSkyLight && requestedWindowIds.contains(item.request.windowId) {
            movingIds.insert(item.request.windowId)
        }
        let moves = writable.filter { movingIds.contains($0.windowId) }.map {
            SkyLightPositionTarget(token: WindowToken(pid: $0.pid, windowId: $0.windowId), frame: $0.frame)
        }
        if !moves.isEmpty { applyPositionsViaSkyLight(moves, allowInactive: true, tracingPark: true) }
        dispatchParkFrameApplications(requests)
    }

    private func deferParkFrames(
        _ writable: [AXFrameApplicationTarget],
        movingViaSkyLight movableIds: Set<Int>?
    ) {
        // A superseded park never ran its SkyLight move, so the replacement inherits it.
        var movingIds = movableIds ?? []
        for item in deferredParkRequests where item.moveViaSkyLight {
            movingIds.insert(item.request.windowId)
        }
        let requests = prepareParkFrameApplications(writable)
        deferredParkRequests.removeAll { !isCurrentPark($0.request) }
        for index in deferredParkRequests.indices
            where movingIds.contains(deferredParkRequests[index].request.windowId)
        {
            deferredParkRequests[index].moveViaSkyLight = true
        }
        Self.appendDeferredParks(requests, movingViaSkyLight: movingIds, to: &deferredParkRequests)
        guard !deferredParkRequests.isEmpty else {
            clearDeferredParkState()
            return
        }
        if deferredParkTimeout == nil {
            deferredParkTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                self?.releaseDeferredParkFrames(force: true)
            }
        }
    }

    private static func appendDeferredParks(
        _ requests: [AXFrameApplicationRequest],
        movingViaSkyLight movableIds: Set<Int>,
        to pending: inout [(request: AXFrameApplicationRequest, moveViaSkyLight: Bool)]
    ) {
        pending.reserveCapacity(pending.count + requests.count)
        for request in requests {
            pending.append((request, movableIds.contains(request.windowId)))
        }
    }

    func deferredParkDependencies(for tokens: Set<WindowToken>) -> Set<Int> {
        guard deferredParkRequests.contains(where: { item in
            let request = item.request
            return tokens.contains(WindowToken(pid: request.pid, windowId: request.windowId))
                && isCurrentPark(request)
        }) else { return [] }
        return deferredParkAwaitedWindowIds
    }

    private func isCurrentPark(_ request: borrowing AXFrameApplicationRequest) -> Bool {
        parkLedger.pendingParkFrameRequest(for: request.windowId)?.requestId == request.requestId
    }

    func hasDeferredPark(for windowId: Int) -> Bool {
        deferredParkRequests.contains { $0.request.windowId == windowId && isCurrentPark($0.request) }
    }

    func releaseDeferredParkFrames(force: Bool = false) {
        pruneDeferredParkState()
        guard !deferredParkRequests.isEmpty else { return }
        deferredParkAwaitedWindowIds = deferredParkAwaitedWindowIds.filter(isAwaitingFrameWrite)
        guard force || deferredParkAwaitedWindowIds.isEmpty else { return }
        var requests: [AXFrameApplicationRequest] = []
        var moves: [SkyLightPositionTarget] = []
        requests.reserveCapacity(deferredParkRequests.count)
        for (request, moveViaSkyLight) in deferredParkRequests {
            requests.append(request)
            if moveViaSkyLight {
                moves.append(SkyLightPositionTarget(
                    token: WindowToken(pid: request.pid, windowId: request.windowId), frame: request.frame
                ))
            }
        }
        clearDeferredParkState()
        if !moves.isEmpty { applyPositionsViaSkyLight(moves, allowInactive: true, tracingPark: true) }
        dispatchParkFrameApplications(requests)
    }

    func pruneDeferredParkState() {
        guard !deferredParkRequests.isEmpty else { return }
        deferredParkRequests.removeAll { !isCurrentPark($0.request) }
        if deferredParkRequests.isEmpty { clearDeferredParkState() }
    }

    func clearDeferredParkState() {
        deferredParkRequests = []
        deferredParkAwaitedWindowIds = []
        deferredParkTimeout?.cancel()
        deferredParkTimeout = nil
    }

    func clearDeferredParkMoves(_ positions: [SkyLightPositionTarget]) {
        for index in deferredParkRequests.indices where deferredParkRequests[index].moveViaSkyLight {
            let windowId = deferredParkRequests[index].request.windowId
            if positions.contains(where: { $0.token.windowId == windowId }) {
                deferredParkRequests[index].moveViaSkyLight = false
            }
        }
    }

    private func extractDeferredParks(
        for windowIds: Set<Int>
    ) -> [(request: AXFrameApplicationRequest, moveViaSkyLight: Bool)] {
        let extracted = deferredParkRequests.filter { windowIds.contains($0.request.windowId) }
        guard !extracted.isEmpty else { return [] }
        deferredParkRequests.removeAll { windowIds.contains($0.request.windowId) }
        if deferredParkRequests.isEmpty { clearDeferredParkState() }
        return extracted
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
        dispatchParkFrameApplications(requests.filter { isCurrentPark($0) })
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
