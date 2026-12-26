// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension AXEventHandler {
    private static let tabSiblingDimensions: ClosedRange<CGFloat> = 34 ... 100

    func hasPendingWindowClose(_ token: WindowToken, workspaceId: WorkspaceDescriptor.ID) -> Bool {
        if hasPendingManagedReplacementDestroy(token, workspaceId: workspaceId, evidence: .windowClosed) {
            return true
        }
        return admissionRetryStateByWindowId.values.contains { state in
            guard let source = state.identityRebindSource,
                  source.closedToken == token
            else { return false }
            return controller?.workspaceManager.handle(for: token) === source.handle
        }
    }

    private func prepareDestroyCandidate(
        windowInfo: WindowServerInfo?,
        token: WindowToken?,
        evidence: WindowDestroyEvidence,
        destroyedAXWindow: AXWindowRef?
    ) -> PreparedDestroy? {
        guard let controller else { return nil }
        guard let token,
              let entry = controller.workspaceManager.entry(for: token),
              let entryAXRef = entry.axRef
        else {
            return nil
        }

        let bundleId = resolveBundleId(token.pid) ?? entry.managedReplacementMetadata?.bundleId
        let windowInfo = WMController.exactWindowServerInfo(windowInfo, for: token)
        let cachedMetadata = overlayWindowServerInfo(
            windowInfo,
            onto: cachedManagedReplacementMetadata(
                for: entry,
                fallbackBundleId: bundleId
            )
        )
        let replacementMetadata: ManagedReplacementMetadata
        if managedReplacementNeedsLiveAXFacts(cachedMetadata) {
            let facts = managedReplacementFacts(
                for: entryAXRef,
                pid: token.pid,
                bundleId: cachedMetadata.bundleId,
                windowInfo: windowInfo,
                includeTitle: false
            )
            let liveMetadata = makeManagedReplacementMetadata(
                bundleId: cachedMetadata.bundleId,
                workspaceId: entry.workspaceId,
                mode: entry.mode,
                facts: facts
            )
            replacementMetadata = cachedMetadata.mergingNonNilValues(from: liveMetadata)
        } else {
            replacementMetadata = cachedMetadata
        }

        return PreparedDestroy(
            token: token,
            replacementMetadata: replacementMetadata,
            evidence: evidence, destroyedAXWindow: destroyedAXWindow
        )
    }

    func handleWindowDestroyed(
        windowId: UInt32,
        pidHint: pid_t?,
        expectedWindow: AXWindowRef? = nil,
        callbackGeneration: UInt64? = nil,
        evidence: WindowDestroyEvidence
    ) {
        handleWindowDestroyed(
            windowId: windowId, pidHint: pidHint, expectedWindow: expectedWindow,
            callbackGeneration: callbackGeneration, evidence: evidence, windowInfo: resolveWindowInfo(windowId)
        )
    }

    func handleWindowDestroyed(
        windowId: UInt32,
        pidHint: pid_t?,
        expectedWindow: AXWindowRef? = nil,
        callbackGeneration: UInt64? = nil,
        evidence: WindowDestroyEvidence,
        windowInfo: WindowServerInfo?
    ) {
        let identityResolution = WindowServerIdentityResolution(windowId: windowId, info: windowInfo)
        let trackedToken = resolveTrackedTokenForDestruction(
            windowId, pidHint: pidHint, identityResolution: identityResolution
        )
        let resolvedToken = trackedToken
            ?? identityResolution.token
            ?? pidHint.map { WindowToken(pid: $0, windowId: Int(windowId)) }
        WindowAdmissionTrace.record(.init(
            action: .admissionDestroyed,
            pid: resolvedToken?.pid ?? pidHint,
            windowId: Int(windowId),
            bundleId: resolvedToken.flatMap { resolveBundleId($0.pid) },
            reason: resolvedToken == nil ? "unresolved_identity" : "resolved_identity",
            callbackGeneration: callbackGeneration,
            axRef: resolvedToken.flatMap { controller?.workspaceManager.entry(for: $0)?.axRef }
        ))

        guard let candidate = prepareDestroyCandidate(
            windowInfo: windowInfo,
            token: trackedToken,
            evidence: evidence, destroyedAXWindow: trackedToken?.pid == pidHint ? expectedWindow : nil
        ) else {
            retireUnmanagedWindowDestruction(.init(
                windowId: windowId, pidHint: pidHint, expectedWindow: expectedWindow,
                callbackGeneration: callbackGeneration, resolvedToken: resolvedToken,
                identityResolution: identityResolution
            ))
            return
        }

        let shouldDelayDestroy = shouldDelayManagedReplacementDestroy(candidate)
        if shouldDelayDestroy,
           handleNativeFullscreenDestroy(candidate.token, evidence: candidate.evidence)
        {
            discardRemovedWindowRuntimeState(candidate.token)
            return
        }
        if shouldDelayDestroy {
            enqueueManagedReplacementDestroy(candidate)
            return
        }

        processPreparedDestroy(candidate)
    }

    private struct UnmanagedWindowDestruction {
        let windowId: UInt32
        let pidHint: pid_t?
        let expectedWindow: AXWindowRef?
        let callbackGeneration: UInt64?
        let resolvedToken: WindowToken?
        let identityResolution: WindowServerIdentityResolution
    }

    private func retireUnmanagedWindowDestruction(_ destruction: UnmanagedWindowDestruction) {
        let windowId = destruction.windowId
        let pidHint = destruction.pidHint
        let expectedWindow = destruction.expectedWindow
        let callbackGeneration = destruction.callbackGeneration
        let resolvedToken = destruction.resolvedToken
        let identityResolution = destruction.identityResolution
        discardUnmanagedDestroyedWindowState(windowId: windowId, resolvedToken: resolvedToken)
        WindowAdmissionTrace.record(
            .init(
                action: .admissionDisappeared,
                pid: resolvedToken?.pid ?? pidHint,
                windowId: Int(windowId),
                reason: "destroy_without_managed_candidate",
                callbackGeneration: callbackGeneration
            )
        )
        clearFocusedTargetForDestroyedWindow(
            windowId: windowId,
            resolvedToken: resolvedToken,
            pidHint: pidHint,
            identityResolution: identityResolution
        )
        if let controller,
           controller.workspaceManager.entry(forWindowId: Int(windowId)) == nil
        {
            if let expectedWindow,
               let pid = pidHint ?? resolvedToken?.pid
            {
                controller.axManager.removeWindowState(pid: pid, expectedWindow: expectedWindow)
            } else if let resolvedToken {
                controller.axManager.removeWindowLedgerState(
                    pid: resolvedToken.pid,
                    windowId: resolvedToken.windowId
                )
                controller.axManager.bindManagedWindows(
                    controller.workspaceManager.entries(forPid: resolvedToken.pid)
                )
            }
        }
        if let resolvedToken {
            scheduleWindowRuleReevaluationIfNeeded(targets: [.pid(resolvedToken.pid)])
        } else if let pid = pidHint {
            scheduleWindowRuleReevaluationIfNeeded(targets: [.pid(pid_t(pid))])
        }
    }

    private func discardUnmanagedDestroyedWindowState(
        windowId: UInt32,
        resolvedToken: WindowToken?
    ) {
        identityAliasesByWindowId.removeValue(forKey: Int(windowId))
        admissionQuarantineByWindowId.removeValue(forKey: Int(windowId))
        clearTerminalFrameFailure(windowId: Int(windowId))
        guard let resolvedToken else { return }
        cancelCreatedWindowRetry(windowId: windowId)
        controller?.clearManualWindowOverride(for: resolvedToken)
        cancelSameAppCloseProbe(matchingFocusedToken: resolvedToken, reason: "destroy_resolved")
    }

    private func clearFocusedTargetForDestroyedWindow(
        windowId: UInt32,
        resolvedToken: WindowToken?,
        pidHint: pid_t?,
        identityResolution: WindowServerIdentityResolution
    ) {
        guard let controller,
              let target = controller.workspaceManager.externalFocusToken
        else { return }

        let matchesResolvedToken = resolvedToken.map { $0 == target } ?? false
        let matchesPidHint = pidHint.map { $0 == target.pid && target.windowId == Int(windowId) } ?? false
        let matchesWindowId = if case .unavailable = identityResolution {
            target.windowId == Int(windowId)
        } else {
            false
        }
        guard matchesResolvedToken || matchesPidHint || matchesWindowId else { return }

        controller.workspaceManager.clearExternalFocusIdentity(matching: target)
    }

    func processPreparedDestroy(_ candidate: PreparedDestroy) {
        handleRemoved(
            token: candidate.token, evidence: candidate.evidence, destroyedAXWindow: candidate.destroyedAXWindow
        )
        clearManagedReplacementFocusTransaction(
            containing: candidate.token,
            workspaceId: candidate.workspaceId,
            reason: "destroy_processed"
        )
    }

    static func windowFrames(ofProcess pid: pid_t) -> [Int: CGRect]? {
        MainThreadAXSpanTrace.measure(.windowServerBatchQuery, pid: pid) {
            guard let windows = CGWindowListCopyWindowInfo(
                [.optionAll, .excludeDesktopElements], kCGNullWindowID
            ) as? [[String: Any]] else { return nil as [Int: CGRect]? }
            return windowFrames(ofProcess: pid, in: windows)
        } succeeded: { $0 != nil }
    }

    static func windowFrames(ofProcess pid: pid_t, in windows: [[String: Any]]) -> [Int: CGRect]? {
        var frames: [Int: CGRect] = [:]
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid {
            guard let windowId = window[kCGWindowNumber as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            frames[windowId] = frame
        }
        return frames.isEmpty ? nil : frames
    }

    func closedWithoutTabSibling(_ burst: PendingManagedReplacementBurst, pid: pid_t) -> Bool {
        guard let manager = controller?.workspaceManager, burst.creates.isEmpty,
              burst.destroys.allSatisfy({
                  $0.candidate.evidence == .windowClosed
                      && manager.nativeFullscreenRecord(for: $0.candidate.token) == nil
                      && manager.layoutReason(for: $0.candidate.token) != .nativeFullscreen
              }),
              let frames = processWindowFramesProvider(pid)
        else { return false }
        let closedFrames = burst.destroys.map(\.candidate.replacementMetadata.frame)
        return !frames.contains { windowId, frame in
            Self.mayBeTabSibling(frame, ofClosed: closedFrames) && manager.entry(forWindowId: windowId) == nil
        }
    }

    static func mayBeTabSibling(_ frame: CGRect, ofClosed closedFrames: [CGRect?]) -> Bool {
        let minimumDimension = closedFrames.map { closed in
            let size = closed?.size ?? .zero
            return (min(size.width, size.height) - FrameTolerance.managedReplacementSize)
                .clamped(to: tabSiblingDimensions)
        }.min() ?? tabSiblingDimensions.lowerBound
        guard min(frame.width, frame.height) >= minimumDimension else { return false }
        return closedFrames.contains { closed in
            closed.map { sharesTabGeometry(frame, with: $0) } ?? true
        }
    }

    // A tab that is not shown can keep an older frame. A scroll, a move or a resize on one display still leaves two of
    // the four alike. A move to another display can change three of them, and then the close is not held for the tab.
    private static func sharesTabGeometry(_ frame: CGRect, with closed: CGRect) -> Bool {
        let matches = [
            abs(frame.minX - closed.minX) <= FrameTolerance.managedReplacementCenter,
            abs(frame.minY - closed.minY) <= FrameTolerance.managedReplacementCenter,
            abs(frame.width - closed.width) <= FrameTolerance.managedReplacementSize,
            abs(frame.height - closed.height) <= FrameTolerance.managedReplacementSize
        ]
        return matches.count(where: { $0 }) >= 2
    }

    func shouldDelayManagedReplacementDestroy(_ candidate: PreparedDestroy) -> Bool {
        candidate.replacementMetadata.bundleId != KittyQuickAccessTerminal.bundleIdentifier
            && managedReplacementCorrelationPolicy(for: candidate.replacementMetadata) != nil
    }
}
