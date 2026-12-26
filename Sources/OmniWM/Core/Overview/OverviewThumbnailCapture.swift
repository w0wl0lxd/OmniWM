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
    private static let startTimeout: Duration = .seconds(3)

    let consumer: OverviewFrameTrace.PreviewConsumer
    let cacheId: UInt64
    let traceRecorder: OverviewFrameTrace.Recorder
    let coordinator: PreviewCaptureCoordinator
    let adoptsProvisionalPreviews: Bool
    private let hasCaptureAccess: @MainActor () -> Bool
    private let streamFactory: StreamFactory?
    private let sleep: @MainActor (Duration) async throws -> Void
    let now: @MainActor () -> CFTimeInterval
    let maximumRetainedPreviewAge: CFTimeInterval
    private var generation: UInt64 = 1
    private var nextSourceId: UInt64 = 0
    private var sources: [ObjectIdentifier: Source] = [:]
    private var sourceOrder: [ObjectIdentifier] = []
    private var starts: [UInt64: Task<Void, Never>] = [:]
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

    private func retire(_ source: Source) {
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

extension OverviewThumbnailCapture {
    private func startQueuedSources() {
        guard hasCaptureAccess() else {
            let refused = sources.values.filter { $0.status == .queued }
            for source in refused { source.status = .failed }
            if !refused.isEmpty { onReadinessChange() }
            return
        }
        var occupied = starts.count
        if usesStrictCoverage {
            for source in sources.values
                where source.status == .running && source.stopsAfterFirstFrame && !source.published
            {
                occupied += 1
            }
        }
        for key in sourceOrder {
            guard occupied < Self.concurrentStartsLimit else { return }
            guard let source = sources[key], source.status == .queued else { continue }
            if usesStrictCoverage, !reserveFirstFrame(for: source) {
                source.status = .failed
                continue
            }
            guard isCurrent(source) else { continue }
            occupied += 1
            source.status = .starting
            start(source, key: key)
        }
    }

    private func reserveFirstFrame(for source: Source) -> Bool {
        guard !source.stopsAfterFirstFrame || !coordinator.isUnderMemoryPressure else { return false }
        let request = source.request
        let (pixels, tooManyPixels) = request.pixelWidth.multipliedReportingOverflow(by: request.pixelHeight)
        let (bytes, tooManyBytes) = pixels.multipliedReportingOverflow(by: MemoryLayout<UInt32>.stride)
        guard !tooManyPixels, !tooManyBytes,
              let reservation = coordinator.reserve(
                  bytes: bytes, prioritizingPresentation: !source.stopsAfterFirstFrame
              )
        else { return false }
        source.firstFrameReservation = reservation
        return true
    }

    func suspendSpeculativeSources() {
        guard usesStrictCoverage else { return }
        for (key, source) in sources where source.stopsAfterFirstFrame {
            retire(source)
            sources.removeValue(forKey: key)
        }
        onReadinessChange()
    }

    private func start(_ source: Source, key: ObjectIdentifier) {
        let sourceId = source.id
        let output = OverviewPreviewStream(
            onReady: { [weak self] in
                Task { @MainActor [weak self] in self?.publish(key: key, sourceId: sourceId) }
            },
            onFailure: { [weak self] in
                Task { @MainActor [weak self] in self?.streamFailed(key: key, sourceId: sourceId) }
            }
        )
        source.output = output
        starts[source.id] = makeStartTask(for: source, output: output)
        source.startTimeoutTask = Task { @MainActor [weak self, sleep] in
            do {
                try await sleep(Self.startTimeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.expireStart(of: source, key: key)
        }
    }

    private func makeStartTask(for source: Source, output: OverviewPreviewStream) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            var startedControl: (any OverviewPreviewStreamControl)?
            do {
                let control: any OverviewPreviewStreamControl
                do {
                    guard let capture = self else { return }
                    control = try await capture.makeControl(request: source.request, output: output)
                }
                try Task.checkCancellation()
                source.control = control
                startedControl = control
                try await control.start()
                guard let capture = self else {
                    control.stop()
                    return
                }
                capture.finishStartTask(for: source, control: control, error: nil)
            } catch {
                guard let capture = self else {
                    startedControl?.stop()
                    return
                }
                capture.finishStartTask(for: source, control: startedControl, error: error)
            }
        }
    }

    private func finishStartTask(
        for source: Source,
        control: (any OverviewPreviewStreamControl)?,
        error: (any Error)?
    ) {
        if let error { ScreenCapturePermissionMonitor.shared.noteCaptureFailure(error) }
        guard starts[source.id] != nil else {
            if let control {
                if source.control === control { source.control = nil }
                control.stop()
            }
            return
        }
        if let error {
            if !(error is CancellationError), error as? SkyLightWindowStream.StartFailure != .windowUnavailable {
                FallbackFiringRecorder.shared.note(.capture, "overviewStreamStartException")
            }
            finishStarting(source, failed: true)
        } else {
            finishStarting(source, failed: false)
        }
    }

    private func expireStart(of source: Source, key: ObjectIdentifier) {
        source.startTimeoutTask = nil
        let start = starts[source.id]
        if start == nil {
            guard usesStrictCoverage, source.stopsAfterFirstFrame, !source.published,
                  source.status == .running, isCurrent(source)
            else { return }
        }
        start?.cancel()
        FallbackFiringRecorder.shared.note(
            .capture, start == nil ? "workspaceSwipeFirstFrameTimeout" : "overviewStreamStartTimeout"
        )
        finishStarting(source, failed: true)
        if sources[key] === source { sources.removeValue(forKey: key) }
    }

    private func finishStarting(_ source: Source, failed: Bool) {
        starts.removeValue(forKey: source.id)
        if isCurrent(source), !failed, source.status != .failed, source.status != .completed {
            source.status = .running
            if !(usesStrictCoverage && source.stopsAfterFirstFrame && !source.published) {
                source.startTimeoutTask?.cancel()
                source.startTimeoutTask = nil
            }
            trace(.previewStarted, source: source)
        } else {
            source.firstFrameReservation = nil
            source.startTimeoutTask?.cancel()
            source.startTimeoutTask = nil
            source.output?.invalidate()
            source.control?.stop()
            source.control = nil
            if source.status != .completed { source.status = .failed }
        }
        startQueuedSources()
        if isCurrent(source) { onReadinessChange() }
    }

    private func isCurrent(_ source: Source) -> Bool {
        source.generation == generation && sources[ObjectIdentifier(source.request.handle)] === source &&
            source.request.handle.token == source.request.token
    }

    private func publish(key: ObjectIdentifier, sourceId: UInt64) {
        guard let source = sources[key], source.id == sourceId,
              isCurrent(source), source.status != .failed,
              let frame = source.output?.take()
        else { return }
        if usesStrictCoverage {
            guard frame.covers(source.request) else {
                finishRefusedFirstFrame(source)
                return
            }
            source.firstFrameReservation = nil
        }
        if usesStrictCoverage || coordinator.enforcesBudget {
            guard coordinator.admitPreview(
                frame, replacing: source.request.handle, in: self,
                prioritizingPresentation: !source.stopsAfterFirstFrame
            ) else {
                finishRefusedFirstFrame(source)
                return
            }
        } else {
            coordinator.invalidateBudgetEstimate()
        }
        previewCache[source.request.handle] = CachedPreview(
            frame: frame,
            token: source.request.token,
            lastRequestedUse: source.lastRequestedUse,
            capturedAt: coordinator.nextUse(),
            capturedMediaTime: now()
        )
        if !source.published {
            source.published = true
            source.startTimeoutTask?.cancel()
            source.startTimeoutTask = nil
            trace(.previewArrived, source: source)
        }
        onPreview(source.request.handle, frame)
        completeFirstFrame(source)
        if usesStrictCoverage, source.status == .completed { startQueuedSources() }
        onReadinessChange()
    }

    private func finishRefusedFirstFrame(_ source: Source) {
        guard source.stopsAfterFirstFrame, !source.published else { return }
        retire(source)
        source.status = .failed
        startQueuedSources()
        onReadinessChange()
    }

    private func completeFirstFrame(_ source: Source) {
        guard source.stopsAfterFirstFrame, source.published, source.status != .completed else { return }
        retire(source)
        source.status = .completed
    }

    private func streamFailed(key: ObjectIdentifier, sourceId: UInt64) {
        guard let source = sources[key], source.id == sourceId, isCurrent(source) else { return }
        source.firstFrameReservation = nil
        source.startTimeoutTask?.cancel()
        source.startTimeoutTask = nil
        source.output?.invalidate()
        source.status = .failed
        if source.stopsAfterFirstFrame { source.control?.stop() }
        source.control = nil
        FallbackFiringRecorder.shared.note(.capture, "overviewStreamException")
        if usesStrictCoverage { startQueuedSources() }
        onReadinessChange()
    }

    private func makeControl(
        request: OverviewPreviewRequest,
        output: OverviewPreviewStream
    ) async throws -> any OverviewPreviewStreamControl {
        if let streamFactory { return try await streamFactory(request, output) }
        guard request.token == request.handle.token, coordinator.isCaptureEligible(request.token) else {
            throw CancellationError()
        }
        return OverviewNativePreviewStream(
            token: request.token, pixelWidth: request.pixelWidth, pixelHeight: request.pixelHeight, output: output
        )
    }

    func notePreviewUse(_ handle: WindowHandle, use: UInt64) {
        sources[ObjectIdentifier(handle)]?.lastRequestedUse = use
    }

    func remove(token: WindowToken) {
        let handles = Set(previewCache.compactMap { handle, cached in
            cached.token == token || handle.token == token ? handle : nil
        }).union(sources.values.compactMap { source in
            source.request.token == token || source.request.handle.token == token ? source.request.handle : nil
        })
        for handle in handles { remove(handle: handle) }
    }
}
