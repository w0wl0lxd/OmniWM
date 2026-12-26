// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore
import ScreenCaptureKit

@MainActor
final class WorkspaceSwipeBackdrop {
    struct CaptureRequest {
        let monitor: Monitor
        let pixelWidth: Int
        let pixelHeight: Int

        init(monitor: Monitor) {
            self.monitor = monitor
            let size = WorkspaceSwipeDisplaySnapshot.pixelSize(
                of: monitor.frame, scale: WorkspaceSwipeDisplaySnapshot.captureScale(monitor.backingScale)
            )
            pixelWidth = size.width
            pixelHeight = size.height
        }

        func covers(_ image: CGImage) -> Bool {
            pixelWidth > 0 && pixelHeight > 0 && image.width >= pixelWidth && image.height >= pixelHeight
        }
    }

    private struct Refresh {
        let id: UInt64
        let task: Task<Void, Never>
        var startedAt: TimeInterval?
    }

    private final class Entry {
        var monitor: Monitor
        var image: CGImage?
        var blurred: CGImage?
        var capturedAt: TimeInterval = 0
        var isInvalidated = false
        var isProvisional = false
        var hasFailed = false
        var retries = 0
        var refresh: Refresh?

        init(monitor: Monitor) {
            self.monitor = monitor
        }
    }

    static let maxCacheAge: TimeInterval = 60
    static let settleDelay: Duration = .milliseconds(300)
    static let idleDelay: Duration = .seconds(1)
    static let videoSettleDelay: Duration = .seconds(8)
    static let retryDelays: [Duration] = [.seconds(2), .seconds(8), .seconds(30)]
    static let captureFallbackKey = "workspaceSwipeDesktopCapture"
    private static let log = LogChannel(category: "workspace-backdrop")

    private let wallpaperCache: OverviewWallpaperCache
    private let captureDesktop: @MainActor (CaptureRequest) async -> CGImage?
    private let coldCaptureIsProvisional: Bool
    private let sleep: @MainActor (Duration) async throws -> Void
    private let now: () -> TimeInterval
    private var entries: [CGDirectDisplayID: Entry] = [:]
    private var lastRefreshId: UInt64 = 0
    private var videoSettleTask: Task<Void, Never>?

    init(
        wallpaperCache: OverviewWallpaperCache? = nil,
        captureDesktop: (@MainActor (CaptureRequest) async -> CGImage?)? = nil,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping () -> TimeInterval = CACurrentMediaTime
    ) {
        let cache = wallpaperCache ?? .desktop()
        self.wallpaperCache = cache
        self.sleep = sleep
        self.now = now
        if let captureDesktop {
            self.captureDesktop = captureDesktop
            coldCaptureIsProvisional = true
        } else if wallpaperCache == nil {
            self.captureDesktop = { await WorkspaceSwipeDesktopCapture.capture($0) }
            coldCaptureIsProvisional = true
        } else {
            self.captureDesktop = { WorkspaceSwipeBackdrop.captureNow($0.monitor, from: cache) }
            coldCaptureIsProvisional = false
        }
    }

    isolated deinit {
        release()
    }

    func image(for monitor: Monitor) -> CGImage? {
        let entry = entry(for: monitor)
        if entry.image == nil || entry.isInvalidated, !entry.hasFailed { captureSynchronously(entry) }
        noteUse(of: entry)
        return entry.image
    }

    func cachedImage(for monitor: Monitor) -> CGImage? {
        let entry = entry(for: monitor)
        noteUse(of: entry)
        return entry.image
    }

    func cachedBlurredImage(for monitor: Monitor) -> CGImage? {
        blurredImage(of: entry(for: monitor))
    }

    func glass(for monitor: Monitor) -> WorkspaceSwipeGlass? {
        guard image(for: monitor) != nil else { return nil }
        return cachedBlurredImage(for: monitor).map { WorkspaceSwipeGlass(image: $0, displayFrame: monitor.frame) }
    }

    func hasImage(for monitor: Monitor) -> Bool {
        let entry = entry(for: monitor)
        guard entry.image != nil, !entry.isInvalidated || entry.hasFailed else { return false }
        if entry.refresh == nil, needsRefresh(entry) { scheduleRefresh(of: entry, after: Self.idleDelay) }
        return true
    }

    func refresh(for monitor: Monitor) {
        refresh(entry(for: monitor))
    }

    func refreshAfterSettling() {
        videoSettleTask?.cancel()
        videoSettleTask = Task { [weak self, sleep] in
            do {
                try await sleep(Self.videoSettleDelay)
                try Task.checkCancellation()
            } catch {
                return
            }
            guard let self else { return }
            for entry in entries.values { refresh(entry) }
        }
    }

    func clear() {
        for entry in entries.values {
            entry.isInvalidated = true
            entry.hasFailed = false
            entry.retries = 0
            scheduleRefresh(of: entry, after: Self.settleDelay)
        }
    }

    func release() {
        videoSettleTask?.cancel()
        videoSettleTask = nil
        for entry in entries.values { entry.refresh?.task.cancel() }
        entries.removeAll()
    }

    private func entry(for monitor: Monitor) -> Entry {
        if let entry = entries[monitor.displayId] {
            if entry.monitor.frame.size == monitor.frame.size, entry.monitor.backingScale == monitor.backingScale {
                entry.monitor = monitor
                return entry
            }
            entry.refresh?.task.cancel()
        }
        let entry = Entry(monitor: monitor)
        entries[monitor.displayId] = entry
        return entry
    }

    private func blurredImage(of entry: Entry) -> CGImage? {
        if entry.blurred == nil, let image = entry.image {
            entry.blurred = WorkspaceSwipeGlass.blurred(image, displaySize: entry.monitor.frame.size)
        }
        return entry.blurred
    }

    private func needsRefresh(_ entry: Entry) -> Bool {
        entry.image == nil || entry.isInvalidated || entry.isProvisional
            || now() - entry.capturedAt >= Self.maxCacheAge
    }

    private func noteUse(of entry: Entry) {
        if let refresh = entry.refresh {
            if refresh.startedAt == nil { scheduleRefresh(of: entry, after: Self.idleDelay) }
        } else if needsRefresh(entry) {
            scheduleRefresh(of: entry, after: Self.idleDelay)
        }
    }

    private func refresh(_ entry: Entry) {
        if entry.refresh?.startedAt == nil { scheduleRefresh(of: entry, after: Self.settleDelay) }
    }
}

extension WorkspaceSwipeBackdrop {
    private static func captureNow(_ monitor: Monitor, from cache: OverviewWallpaperCache) -> CGImage? {
        cache.captureUncached(in: ScreenCoordinateSpace.toWindowServer(rect: monitor.frame))
    }

    private func captureSynchronously(_ entry: Entry) {
        let startedAt = now()
        let image = Self.captureNow(entry.monitor, from: wallpaperCache)
        logCapture(image, of: CaptureRequest(monitor: entry.monitor), startedAt: startedAt, isAsynchronous: false)
        guard let image else {
            noteFailure(of: entry)
            return
        }
        store(image, in: entry, isProvisional: coldCaptureIsProvisional)
        if !coldCaptureIsProvisional {
            entry.refresh?.task.cancel()
            entry.refresh = nil
        }
    }

    private func scheduleRefresh(of entry: Entry, after delay: Duration) {
        entry.refresh?.task.cancel()
        lastRefreshId &+= 1
        let id = lastRefreshId
        let displayId = entry.monitor.displayId
        let task = Task { [weak self, sleep, captureDesktop] in
            do {
                try await sleep(delay)
                try Task.checkCancellation()
            } catch {
                return
            }
            guard let request = self?.startRefresh(id, displayId: displayId) else { return }
            let image = await captureDesktop(request)
            guard !Task.isCancelled else { return }
            self?.finishRefresh(id, request: request, image: image)
        }
        entry.refresh = Refresh(id: id, task: task)
    }

    private func startRefresh(_ id: UInt64, displayId: CGDirectDisplayID) -> CaptureRequest? {
        guard let entry = entries[displayId], entry.refresh?.id == id else { return nil }
        entry.refresh?.startedAt = now()
        return CaptureRequest(monitor: entry.monitor)
    }

    private func finishRefresh(_ id: UInt64, request: CaptureRequest, image: CGImage?) {
        guard let entry = entries[request.monitor.displayId], let refresh = entry.refresh, refresh.id == id
        else { return }
        entry.refresh = nil
        logCapture(image, of: request, startedAt: refresh.startedAt ?? now(), isAsynchronous: true)
        guard let image, request.covers(image) else {
            noteFailure(of: entry)
            return
        }
        store(image, in: entry, isProvisional: false)
        _ = blurredImage(of: entry)
    }

    private func store(_ image: CGImage, in entry: Entry, isProvisional: Bool) {
        entry.image = image
        entry.blurred = nil
        entry.capturedAt = now()
        entry.isInvalidated = false
        entry.isProvisional = isProvisional
        entry.hasFailed = false
        entry.retries = 0
    }

    private func noteFailure(of entry: Entry) {
        FallbackFiringRecorder.shared.note(.capture, Self.captureFallbackKey)
        entry.hasFailed = true
        guard entry.retries < Self.retryDelays.count else { return }
        let delay = Self.retryDelays[entry.retries]
        entry.retries += 1
        scheduleRefresh(of: entry, after: delay)
    }

    private func logCapture(
        _ image: CGImage?, of request: CaptureRequest, startedAt: TimeInterval, isAsynchronous: Bool
    ) {
        let milliseconds = Int(((now() - startedAt) * 1000).rounded())
        let width = image?.width ?? 0
        let height = image?.height ?? 0
        let result = "display=\(request.monitor.displayId) async=\(isAsynchronous ? 1 : 0) width=\(width) height=\(height)"
        let requested = "requestedWidth=\(request.pixelWidth) requestedHeight=\(request.pixelHeight)"
        Self.log.notice("\(result) \(requested) ms=\(milliseconds)")
    }
}

@MainActor
enum WorkspaceSwipeDesktopCapture {
    static func capture(_ request: WorkspaceSwipeBackdrop.CaptureRequest) async -> CGImage? {
        guard ScreenCapturePermissionMonitor.shared.isGranted else { return nil }
        let monitor = request.monitor
        let deadline = ContinuousClock.now.advanced(by: WorkspaceSwipeDisplaySnapshot.captureTimeout)
        let contentOutcome = await WorkspaceSwipeSnapshotReply<SCShareableContent>.outcome(until: deadline) { reply in
            SCShareableContent
                .getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { @Sendable content, error in
                    reply(content, error)
                }
        }
        guard let content = WorkspaceSwipeDisplaySnapshot.value(of: contentOutcome), !Task.isCancelled,
              let display = content.displays.first(where: { $0.displayID == monitor.displayId }),
              display.frame.size == monitor.frame.size, request.pixelWidth > 0, request.pixelHeight > 0
        else { return nil }
        let desktop = content.windows.filter {
            SkyLight.isDesktopLevel($0.windowLayer) && $0.frame.intersects(display.frame)
        }
        guard desktop.contains(where: { SkyLight.isWallpaperLevel($0.windowLayer) }) else { return nil }
        let filter = SCContentFilter(display: display, including: desktop)
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(origin: .zero, size: display.frame.size)
        config.width = request.pixelWidth
        config.height = request.pixelHeight
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.captureDynamicRange = .SDR
        config.colorSpaceName = CGColorSpace.sRGB
        config.backgroundColor = .clear
        config.shouldBeOpaque = false
        config.showsCursor = false
        config.capturesAudio = false
        config.captureMicrophone = false
        let imageOutcome = await WorkspaceSwipeSnapshotReply<CGImage>.outcome(until: deadline) { reply in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { @Sendable image, error in
                reply(image, error)
            }
        }
        // ScreenCaptureKit documents that this filter leaves out the desktop background. A picture
        // without the wallpaper has clear pixels, and the caller then keeps the image it has.
        return WorkspaceSwipeDisplaySnapshot.value(of: imageOutcome).flatMap {
            SkyLight.isOpaqueEverywhere($0) ? $0 : nil
        }
    }
}
