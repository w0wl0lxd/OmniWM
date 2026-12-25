// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import IOSurface
import QuartzCore

extension OverviewThumbnailCapture {
    var pinsAllRetainedPreviews: Bool {
        isPresenting && !usesStrictCoverage
    }

    var budgetUsage: PreviewCaptureCoordinator.BudgetUsage {
        coordinator.budgetUsage
    }

    func reserveSnapshot(bytes: Int) -> PreviewCaptureCoordinator.Reservation? {
        coordinator.reserve(bytes: bytes, prioritizingPresentation: true)
    }

    func pinPresentation(_ frames: [OverviewPreviewFrame]) -> PreviewCaptureCoordinator.Presentation? {
        coordinator.pinPresentation(frames)
    }

    func preview(for handle: WindowHandle) -> OverviewPreviewFrame? {
        let currentTime = now()
        guard let cached = usableCachedPreview(for: handle, at: currentTime) else {
            return adoptsProvisionalPreviews ? adoptSharedPreview(for: handle, satisfying: nil, at: currentTime) : nil
        }
        return touch(cached, for: handle)
    }

    func preview(satisfying request: OverviewPreviewRequest) -> OverviewPreviewFrame? {
        guard request.token == request.handle.token else { return nil }
        let currentTime = now()
        if let cached = usableCachedPreview(for: request.handle, at: currentTime), cached.frame.covers(request) {
            return touch(cached, for: request.handle)
        }
        return adoptSharedPreview(for: request.handle, satisfying: request, at: currentTime)
    }

    func discardStalePreviews(
        represented: Set<WindowHandle>,
        retainingUnrepresented: Bool,
        discardingExpired: Bool
    ) {
        let currentTime = now()
        for (handle, cached) in previewCache {
            let reason: OverviewFrameTrace.PreviewReason
            if cached.token != handle.token {
                reason = .tokenChanged
            } else if !retainingUnrepresented, !represented.contains(handle) {
                reason = .unrepresented
            } else if discardingExpired, isExpired(cached, at: currentTime) {
                reason = .expired
            } else {
                continue
            }
            removeCachedPreview(for: handle, reason: reason)
            onPreview(handle, nil)
        }
    }

    func evictExpiredRetainedPreviews() {
        guard !isPresenting, !previewCache.isEmpty else { return }
        let currentTime = now()
        for (handle, cached) in previewCache where isExpired(cached, at: currentTime) {
            removeCachedPreview(for: handle, reason: .expired)
            onPreview(handle, nil)
        }
    }

    private func isExpired(_ cached: CachedPreview, at currentTime: CFTimeInterval) -> Bool {
        !usesStrictCoverage && currentTime - cached.capturedMediaTime > maximumRetainedPreviewAge
    }

    private func usableCachedPreview(for handle: WindowHandle, at currentTime: CFTimeInterval) -> CachedPreview? {
        guard let cached = previewCache[handle] else { return nil }
        if cached.token != handle.token {
            removeCachedPreview(for: handle, reason: .tokenChanged)
            return nil
        }
        if !isPresenting, isExpired(cached, at: currentTime) {
            removeCachedPreview(for: handle, reason: .expired)
            return nil
        }
        return cached
    }

    func discardInsufficientPreviews(for requests: some Sequence<OverviewPreviewRequest>) {
        for request in requests {
            guard request.token == request.handle.token, let cached = previewCache[request.handle],
                  cached.token != request.token || !cached.frame.covers(request)
            else { continue }
            let reason: OverviewFrameTrace.PreviewReason = cached.token == request.token
                ? .insufficientPixels : .tokenChanged
            removeCachedPreview(for: request.handle, reason: reason)
        }
    }

    private func touch(_ cached: CachedPreview, for handle: WindowHandle) -> OverviewPreviewFrame {
        let use = coordinator.nextUse()
        previewCache[handle]?.lastRequestedUse = use
        notePreviewUse(handle, use: use)
        return cached.frame
    }

    func forEachRetainedPreview(_ body: (WindowHandle, OverviewPreviewFrame, UInt64) -> Void) {
        for (handle, cached) in previewCache {
            body(handle, cached.frame, cached.lastRequestedUse)
        }
    }

    func retainedPreview(matching token: WindowToken) -> PreviewCaptureCoordinator.SharedPreview? {
        let currentTime = now()
        return previewCache.first {
            $0.key.token == token && $0.value.token == token
                && (isPresenting || !isExpired($0.value, at: currentTime))
        }.map {
            PreviewCaptureCoordinator.SharedPreview(
                frame: $0.value.frame,
                capturedAt: $0.value.capturedAt,
                capturedMediaTime: $0.value.capturedMediaTime
            )
        }
    }

    func evictRetainedPreview(for handle: WindowHandle) {
        removeCachedPreview(for: handle, reason: .budget)
        onPreview(handle, nil)
    }

    func adoptSharedPreviews(
        for requests: inout [ObjectIdentifier: OverviewPreviewRequest],
        droppingSatisfied: (WindowHandle) -> Bool
    ) {
        let currentTime = now()
        for (key, request) in requests {
            if let cached = previewCache[request.handle], cached.token == request.token {
                if usesStrictCoverage, droppingSatisfied(request.handle), cached.frame.covers(request) {
                    requests.removeValue(forKey: key)
                }
                continue
            }
            guard let frame = adoptSharedPreview(
                for: request.handle,
                satisfying: adoptsProvisionalPreviews && !usesStrictCoverage ? nil : request,
                at: currentTime
            ) else { continue }
            onPreview(request.handle, frame)
            if droppingSatisfied(request.handle), frame.covers(request) { requests.removeValue(forKey: key) }
        }
    }

    private func adoptSharedPreview(
        for handle: WindowHandle,
        satisfying request: OverviewPreviewRequest?,
        at currentTime: CFTimeInterval
    ) -> OverviewPreviewFrame? {
        guard let shared = coordinator.sharedPreview(
            for: handle.token,
            excluding: self,
            satisfying: request,
            maximumAge: usesStrictCoverage ? nil : maximumRetainedPreviewAge,
            now: currentTime
        ) else { return nil }
        previewCache[handle] = CachedPreview(
            frame: shared.frame,
            token: handle.token,
            lastRequestedUse: coordinator.nextUse(),
            capturedAt: shared.capturedAt,
            capturedMediaTime: shared.capturedMediaTime
        )
        if traceRecorder.isActive {
            traceRecorder.record(record(
                .previewAdopted,
                token: handle.token,
                pixelWidth: shared.frame.surface.width,
                pixelHeight: shared.frame.surface.height,
                bytes: shared.frame.surface.allocationSize
            ))
        }
        return shared.frame
    }

    func releaseCache(reason: CacheReleaseReason = .explicitRelease) {
        guard !isPresenting || usesStrictCoverage && reason == .memoryPressure else { return }
        let handles = Array(previewCache.keys)
        if traceRecorder.isActive {
            for cached in previewCache.values {
                traceEviction(cached, reason: reason.traceReason, cachedCount: 0)
            }
        }
        previewCache.removeAll()
        for handle in handles { onPreview(handle, nil) }
    }

    func removeCachedPreview(for handle: WindowHandle, reason: OverviewFrameTrace.PreviewReason) {
        guard let cached = previewCache.removeValue(forKey: handle) else { return }
        traceEviction(cached, reason: reason)
    }

    func trace(_ event: OverviewFrameTrace.Event, source: Source) {
        guard traceRecorder.isActive else { return }
        let cached = previewCache[source.request.handle]
        traceRecorder.record(record(
            event,
            sourceId: source.id,
            requestedAt: source.requestedAt,
            sequence: UInt64(source.request.token.windowId),
            token: source.request.token,
            reason: event == .previewRequested ? (cached == nil ? .cacheMiss : .cachedRefresh) : nil,
            pixelWidth: source.request.pixelWidth,
            pixelHeight: source.request.pixelHeight,
            bytes: cached?.frame.surface.allocationSize ?? 0
        ))
    }

    func record(
        _ event: OverviewFrameTrace.Event,
        sourceId: UInt64 = 0,
        requestedAt: CFTimeInterval? = nil,
        sequence: UInt64 = 0,
        token: WindowToken? = nil,
        reason: OverviewFrameTrace.PreviewReason? = nil,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        bytes: Int = 0,
        cachedCount: Int? = nil
    ) -> OverviewFrameTrace.Record {
        let now = CACurrentMediaTime()
        return OverviewFrameTrace.Record(
            event: event,
            mediaTime: now,
            displayId: 0,
            generation: sourceId,
            sequence: sequence,
            progress: 0,
            durationMs: requestedAt.map { (now - $0) * 1000 } ?? 0,
            waitMs: 0,
            targetLeadMs: 0,
            pendingInvalidations: 0,
            endpointScheduled: false,
            sessionCompleted: false,
            preview: OverviewFrameTrace.Preview(
                consumer: consumer,
                cacheId: cacheId,
                pid: token?.pid ?? 0,
                windowId: token?.windowId ?? 0,
                reason: reason,
                firstFrameOnly: stopsAfterFirstFrame,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
                bytes: bytes,
                cachedCount: cachedCount ?? previewCache.count
            )
        )
    }

    private func traceEviction(
        _ cached: CachedPreview,
        reason: OverviewFrameTrace.PreviewReason,
        cachedCount: Int? = nil
    ) {
        guard traceRecorder.isActive else { return }
        traceRecorder.record(record(
            .previewEvicted,
            token: cached.token,
            reason: reason,
            pixelWidth: cached.frame.surface.width,
            pixelHeight: cached.frame.surface.height,
            bytes: cached.frame.surface.allocationSize,
            cachedCount: cachedCount
        ))
    }
}

extension OverviewThumbnailCapture {
    enum CacheReleaseReason {
        case memoryPressure, shutdown, explicitRelease

        var traceReason: OverviewFrameTrace.PreviewReason {
            switch self {
            case .memoryPressure: .memoryPressure
            case .shutdown: .shutdown
            case .explicitRelease: .explicitRelease
            }
        }
    }
}
