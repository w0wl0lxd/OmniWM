// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
import IOSurface
import QuartzCore

@MainActor
final class OverviewThumbnailCapture {
    typealias StreamFactory = @MainActor (OverviewPreviewRequest, OverviewPreviewStream) async throws
        -> any OverviewPreviewStreamControl

    private static var nextCacheId: UInt64 = 0
    static let concurrentStartsLimit = 4

    enum Status {
        case queued, starting, running, completed, failed
    }

    final class Source {
        let id: UInt64
        let generation: UInt64
        let request: OverviewPreviewRequest
        var stopsAfterFirstFrame = false
        let requestedAt = CACurrentMediaTime()
        var status = Status.queued
        var published = false
        var lastRequestedUse: UInt64 = 0
        var output: OverviewPreviewStream?
        var control: (any OverviewPreviewStreamControl)?
        var startTimeoutTask: Task<Void, Never>?
        var firstFrameReservation: PreviewCaptureCoordinator.Reservation?

        init(id: UInt64, generation: UInt64, request: OverviewPreviewRequest) {
            self.id = id
            self.generation = generation
            self.request = request
        }
    }

    struct CachedPreview {
        let frame: OverviewPreviewFrame
        let token: WindowToken
        var lastRequestedUse: UInt64
        let capturedAt: UInt64
        let capturedMediaTime: CFTimeInterval
    }

    static let defaultMaximumRetainedPreviewAge: CFTimeInterval = 15
    static let startTimeout: Duration = .seconds(3)

    let consumer: OverviewFrameTrace.PreviewConsumer
    let cacheId: UInt64
    let traceRecorder: OverviewFrameTrace.Recorder
    let coordinator: PreviewCaptureCoordinator
    let adoptsProvisionalPreviews: Bool
    let hasCaptureAccess: @MainActor () -> Bool
    let streamFactory: StreamFactory?
    let sleep: @MainActor (Duration) async throws -> Void
    let now: @MainActor () -> CFTimeInterval
    let maximumRetainedPreviewAge: CFTimeInterval
    var generation: UInt64 = 1
    var nextSourceId: UInt64 = 0
    var sources: [ObjectIdentifier: Source] = [:]
    var sourceOrder: [ObjectIdentifier] = []
    var starts: [UInt64: Task<Void, Never>] = [:]
    var previewCache: [WindowHandle: CachedPreview] = [:]
    let maximumRetainedBytes: Int
    var stopsAfterFirstFrame = false
    private(set) var isPresenting = false
    var onPreview: @MainActor (WindowHandle, OverviewPreviewFrame?) -> Void = { _, _ in }
    var onReadinessChange: @MainActor () -> Void = {}
    var onCaptureStarted: @MainActor () -> Void = {}

    init(
        coordinator: PreviewCaptureCoordinator = .shared,
        consumer: OverviewFrameTrace.PreviewConsumer = .overview,
        traceRecorder: OverviewFrameTrace.Recorder = OverviewFrameTrace.shared,
        hasCaptureAccess: @escaping @MainActor () -> Bool = { ScreenCapturePermissionMonitor.shared.isGranted },
        adoptsProvisionalPreviews: Bool = true,
        maximumRetainedBytes: Int = 128 * 1_024 * 1_024,
        maximumRetainedPreviewAge: CFTimeInterval = OverviewThumbnailCapture.defaultMaximumRetainedPreviewAge,
        now: @escaping @MainActor () -> CFTimeInterval = CACurrentMediaTime,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        streamFactory: StreamFactory? = nil
    ) {
        Self.nextCacheId &+= 1
        cacheId = Self.nextCacheId
        self.consumer = consumer
        self.traceRecorder = traceRecorder
        self.coordinator = coordinator
        self.adoptsProvisionalPreviews = adoptsProvisionalPreviews
        self.hasCaptureAccess = hasCaptureAccess
        self.maximumRetainedBytes = max(0, maximumRetainedBytes)
        self.maximumRetainedPreviewAge = max(0, maximumRetainedPreviewAge)
        self.now = now
        self.streamFactory = streamFactory
        self.sleep = sleep
        coordinator.register(self)
    }

    isolated deinit {
        for source in sources.values { retire(source) }
        sources.removeAll()
        sourceOrder.removeAll()
        coordinator.retireCapture(swiping: usesStrictCoverage)
    }

    var hasPendingFirstFrames: Bool {
        sources.values.contains { !$0.published && $0.status != .failed && $0.status != .completed }
    }

    var cachedByteCount: Int {
        previewCache.values.reduce(0) { $0 + $1.frame.surface.allocationSize }
    }

    var usesStrictCoverage: Bool {
        consumer == .workspaceSwipe
    }

    func reconcile(
        represented: Set<WindowHandle>, visible: [OverviewPreviewRequest],
        prioritizing selectedHandle: WindowHandle? = nil,
        retainingUnrepresentedPreviews: Bool = false,
        firstFrameOnly: Bool = false,
        firstFrameHandles: Set<WindowHandle> = [],
        refreshing: Set<WindowHandle> = [],
        requiresFreshFrames: Bool = false
    ) {
        let wasPresenting = isPresenting
        isPresenting = true
        stopsAfterFirstFrame = firstFrameOnly
        discardStalePreviews(
            represented: represented,
            retainingUnrepresented: retainingUnrepresentedPreviews,
            discardingExpired: !wasPresenting
        )
        var requests = OverviewThumbnailSizing.collectRequests(
            represented: represented, visible: visible, selectedHandle: selectedHandle, sourceOrder: &sourceOrder
        )
        if usesStrictCoverage { discardInsufficientPreviews(for: requests.values) }
        if !requiresFreshFrames {
            adoptSharedPreviews(for: &requests) {
                (firstFrameOnly || firstFrameHandles.contains($0)) && !refreshing.contains($0)
            }
        }
        retireStaleSources(
            for: requests, firstFrameOnly: firstFrameOnly, firstFrameHandles: firstFrameHandles, refreshing: refreshing
        )
        guard !requests.isEmpty, hasCaptureAccess() else {
            for source in sources.values { retire(source) }
            sources.removeAll()
            onReadinessChange()
            return
        }
        var added = false
        for key in sourceOrder {
            guard sources[key] == nil, let request = requests[key] else { continue }
            nextSourceId &+= 1
            let source = Source(id: nextSourceId, generation: generation, request: request)
            source.stopsAfterFirstFrame = firstFrameOnly || firstFrameHandles.contains(request.handle)
            sources[key] = source
            trace(.previewRequested, source: source)
            added = true
        }
        for key in sourceOrder.reversed() {
            guard let source = sources[key] else { continue }
            let use = coordinator.nextUse()
            source.lastRequestedUse = use
            previewCache[source.request.handle]?.lastRequestedUse = use
            completeFirstFrame(source)
        }
        if added { onCaptureStarted() }
        startQueuedSources()
        onReadinessChange()
    }

    private func retireStaleSources(
        for requests: [ObjectIdentifier: OverviewPreviewRequest],
        firstFrameOnly: Bool,
        firstFrameHandles: Set<WindowHandle>,
        refreshing: Set<WindowHandle>
    ) {
        for (key, source) in sources {
            let request = requests[key]
            let live = request.map { !firstFrameOnly && !firstFrameHandles.contains($0.handle) } ?? false
            let isSpent = live
                ? source.status == .completed : source.published && refreshing.contains(source.request.handle)
            guard let request, request.token == source.request.token, !isSpent,
                  !usesStrictCoverage || request == source.request && source.status != .failed
            else {
                retire(source)
                sources.removeValue(forKey: key)
                continue
            }
            if usesStrictCoverage || firstFrameOnly || live { source.stopsAfterFirstFrame = !live }
        }
    }

    func remove(handle: WindowHandle) {
        let key = ObjectIdentifier(handle)
        let source = sources.removeValue(forKey: key)
        if let source { retire(source) }
        sourceOrder.removeAll { $0 == key }
        removeCachedPreview(for: handle, reason: .removed)
        onPreview(handle, nil)
        if usesStrictCoverage, let source, source.status == .running, source.stopsAfterFirstFrame, !source.published {
            startQueuedSources()
        }
        onReadinessChange()
    }

    func clear() {
        generation &+= 1
        isPresenting = false
        for source in sources.values { retire(source) }
        sources.removeAll()
        sourceOrder.removeAll()
        coordinator.trimRetainedPreviews()
        if traceRecorder.isActive {
            traceRecorder.record(record(.previewCacheCleared, reason: .retained, bytes: cachedByteCount))
        }
    }

    func retire(_ source: Source) {
        source.firstFrameReservation = nil
        source.startTimeoutTask?.cancel()
        source.startTimeoutTask = nil
        source.output?.invalidate()
        if starts[source.id] != nil {
            starts[source.id]?.cancel()
        } else {
            source.control?.stop()
            source.control = nil
        }
    }
}
