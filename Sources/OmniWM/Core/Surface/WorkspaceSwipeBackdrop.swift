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
    private var blurred: (wallpaper: CGImage, image: CGImage?)?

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

    func glass(for monitor: Monitor) -> WorkspaceSwipeGlass? {
        guard let wallpaper = image(for: monitor) else { return nil }
        if blurred?.wallpaper !== wallpaper {
            blurred = (wallpaper, WorkspaceSwipeGlass.blurred(wallpaper, displaySize: monitor.frame.size))
        }
        return blurred?.image.map { WorkspaceSwipeGlass(image: $0, displayFrame: monitor.frame) }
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
        blurred = nil
        wallpaperCache.clear()
    }
}
