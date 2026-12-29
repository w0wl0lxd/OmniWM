// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension OverviewThumbnailCapture {
    func startQueuedSources() {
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

    func completeFirstFrame(_ source: Source) {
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
        if let start = starts.removeValue(forKey: source.id) {
            start.cancel()
        }
        source.control?.stop()
        source.control = nil
        FallbackFiringRecorder.shared.note(.capture, "overviewStreamException")
        startQueuedSources()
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
