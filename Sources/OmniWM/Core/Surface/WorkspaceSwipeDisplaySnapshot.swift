// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ScreenCaptureKit

@MainActor
enum WorkspaceSwipeDisplaySnapshot {
    static func capture(monitor: Monitor, frame: CGRect, registry: OwnedWindowRegistry) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == monitor.displayId }) else {
                return nil
            }
            let iconLayer = Int(CGWindowLevelForKey(.desktopIconWindow))
            let included = content.windows.filter {
                $0.windowLayer != iconLayer && registry.isCaptureEligible(windowNumber: Int($0.windowID))
            }
            let rect = ScreenCoordinateSpace.toWindowServer(rect: frame)
            let config = configuration(
                frame: frame,
                sourceRect: rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY),
                scale: backingScale(for: monitor)
            )
            return try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: display, including: included),
                configuration: config
            )
        } catch {
            ScreenCapturePermissionMonitor.shared.noteCaptureFailure(error)
            FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeSnapshotException")
            return nil
        }
    }

    static func configuration(frame: CGRect, sourceRect: CGRect, scale: CGFloat) -> SCStreamConfiguration {
        let scale = scale.isFinite ? max(1, scale) : 1
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = Int(ceil(frame.width * scale))
        config.height = Int(ceil(frame.height * scale))
        config.showsCursor = false
        config.capturesAudio = false
        return config
    }

    private static func backingScale(for monitor: Monitor) -> CGFloat {
        NSScreen.screens.first { $0.displayId == monitor.displayId }?.backingScaleFactor ?? 1
    }
}
