// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class WorkspaceSwipeBackdrop {
    static let maxCacheAge: TimeInterval = 60

    private let wallpaperCache: OverviewWallpaperCache
    private let now: () -> TimeInterval
    private var capturedAt: TimeInterval?

    init(
        wallpaperCache: OverviewWallpaperCache = OverviewWallpaperCache(),
        now: @escaping () -> TimeInterval = CACurrentMediaTime
    ) {
        self.wallpaperCache = wallpaperCache
        self.now = now
    }

    func image(for monitor: Monitor) -> CGImage? {
        expireIfStale()
        let key = cacheKey(for: monitor)
        let image = wallpaperCache.image(for: monitor.displayId, maxPixelSize: key.maxPixelSize, frame: key.frame)
        if image != nil, capturedAt == nil {
            capturedAt = now()
        }
        return image
    }

    func hasImage(for monitor: Monitor) -> Bool {
        expireIfStale()
        let key = cacheKey(for: monitor)
        return wallpaperCache.hasCapturedImage(for: monitor.displayId, maxPixelSize: key.maxPixelSize, frame: key.frame)
    }

    private func expireIfStale() {
        guard let capturedAt, now() - capturedAt >= Self.maxCacheAge else { return }
        clear()
    }

    private func cacheKey(for monitor: Monitor) -> (maxPixelSize: Int, frame: CGRect) {
        (
            OverviewWallpaperCache.bucketedPixelSize(max(monitor.frame.width, monitor.frame.height)),
            ScreenCoordinateSpace.toWindowServer(rect: monitor.frame)
        )
    }

    func clear() {
        capturedAt = nil
        wallpaperCache.clear()
    }
}
