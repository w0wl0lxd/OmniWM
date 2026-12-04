// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class WorkspaceSwipeBackdrop {
    static let maximumImageAge: CFTimeInterval = 60

    private struct NotificationRegistration {
        let center: NotificationCenter
        let token: NSObjectProtocol
    }

    private let wallpaperCache: OverviewWallpaperCache
    private let now: @MainActor () -> CFTimeInterval
    private var imageSince: CFTimeInterval?
    private var observations: [NotificationRegistration] = []

    init(
        wallpaperCache: OverviewWallpaperCache = OverviewWallpaperCache(),
        now: @escaping @MainActor () -> CFTimeInterval = { CACurrentMediaTime() },
        screenCenter: NotificationCenter = .default,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.wallpaperCache = wallpaperCache
        self.now = now
        installObservers(screenCenter: screenCenter, workspaceCenter: workspaceCenter)
    }

    isolated deinit {
        for registration in observations { registration.center.removeObserver(registration.token) }
    }

    func image(for monitor: Monitor) -> CGImage? {
        expireIfNeeded()
        let key = cacheKey(for: monitor)
        let image = wallpaperCache.image(for: monitor.displayId, maxPixelSize: key.maxPixelSize, frame: key.frame)
        if image != nil, imageSince == nil { imageSince = now() }
        return image
    }

    func hasImage(for monitor: Monitor) -> Bool {
        expireIfNeeded()
        let key = cacheKey(for: monitor)
        return wallpaperCache.hasCapturedImage(for: monitor.displayId, maxPixelSize: key.maxPixelSize, frame: key.frame)
    }

    private func cacheKey(for monitor: Monitor) -> (maxPixelSize: Int, frame: CGRect) {
        (
            OverviewWallpaperCache.bucketedPixelSize(max(monitor.frame.width, monitor.frame.height)),
            ScreenCoordinateSpace.toWindowServer(rect: monitor.frame)
        )
    }

    func clear() {
        imageSince = nil
        wallpaperCache.clear()
    }

    func invalidate() {
        clear()
    }

    private func expireIfNeeded() {
        guard let imageSince, now() - imageSince > Self.maximumImageAge else { return }
        clear()
    }

    private func installObservers(screenCenter: NotificationCenter, workspaceCenter: NotificationCenter) {
        let sources: [(NotificationCenter, Notification.Name)] = [
            (screenCenter, NSApplication.didChangeScreenParametersNotification),
            (workspaceCenter, NSWorkspace.activeSpaceDidChangeNotification)
        ]
        observations = sources.map { center, name in
            NotificationRegistration(
                center: center,
                token: center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.invalidate() }
                }
            )
        }
    }
}
