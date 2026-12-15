// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ScreenCaptureKit

@MainActor
enum WorkspaceSwipeDisplaySnapshot {
    struct Key: Equatable, Sendable {
        let workspace: WorkspaceDescriptor.ID?
        let monitor: Monitor.ID
        let frame: CGRect
        let scale: CGFloat

        init(monitor: Monitor, frame: CGRect?, workspace: WorkspaceDescriptor.ID?) {
            self.workspace = workspace
            self.monitor = monitor.id
            self.frame = frame ?? monitor.visibleFrame
            scale = WorkspaceSwipeDisplaySnapshot.captureScale(monitor.backingScale)
        }

        var hasValidFrame: Bool {
            !frame.isNull && !frame.isInfinite
                && frame.origin.x.isFinite && frame.origin.y.isFinite
                && frame.size.hasFinitePositiveDimensions()
        }

        var estimatedBytes: Int {
            WorkspaceSwipeDisplaySnapshot.estimatedBytes(of: frame, scale: scale)
        }

        func covers(_ image: CGImage) -> Bool {
            let size = WorkspaceSwipeDisplaySnapshot.pixelSize(of: frame, scale: scale)
            guard size.width > 0, size.height > 0 else { return false }
            return image.width >= size.width && image.height >= size.height
        }
    }

    static let sharpSetBudget = PreviewCaptureCoordinator.workspaceSwipeBudget / 2

    nonisolated static func captureScale(_ backingScale: CGFloat) -> CGFloat {
        guard backingScale.isFinite, backingScale > 0 else { return 1 }
        return min(2, backingScale)
    }

    nonisolated static func pixelSize(of frame: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        guard scale.isFinite, scale > 0,
              frame.size.hasFinitePositiveDimensions()
        else { return (0, 0) }
        let scaledWidth = ceil(frame.size.width * scale)
        let scaledHeight = ceil(frame.size.height * scale)
        guard let width = Int(exactly: scaledWidth),
              let height = Int(exactly: scaledHeight)
        else { return (0, 0) }
        return (width, height)
    }

    nonisolated static func estimatedBytes(of frame: CGRect, scale: CGFloat) -> Int {
        let size = pixelSize(of: frame, scale: scale)
        let (pixels, pixelsOverflow) = size.width.multipliedReportingOverflow(by: size.height)
        guard !pixelsOverflow else { return .max }
        let (bytes, bytesOverflow) = pixels.multipliedReportingOverflow(by: MemoryLayout<UInt32>.size)
        return bytesOverflow ? .max : bytes
    }

    static func shouldIncludeWindow(
        layer: Int, windowNumber: Int, registry: OwnedWindowRegistry
    ) -> Bool {
        layer > Int(CGWindowLevelForKey(.desktopIconWindow))
            && registry.isCaptureEligible(windowNumber: windowNumber)
    }

    nonisolated private static let clearBackgroundColor = CGColor.clear

    nonisolated static func makeConfiguration(
        frame: CGRect, displayFrame: CGRect, backingScale: CGFloat
    ) -> SCStreamConfiguration? {
        let pixels = pixelSize(of: frame, scale: captureScale(backingScale))
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let rect = ScreenCoordinateSpace.toWindowServer(rect: frame)
        let config = SCStreamConfiguration()
        config.sourceRect = rect.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
        config.width = pixels.width
        config.height = pixels.height
        config.showsCursor = false
        config.capturesAudio = false
        config.backgroundColor = clearBackgroundColor
        config.shouldBeOpaque = false
        return config
    }

    static func capture(monitor: Monitor, frame: CGRect, registry: OwnedWindowRegistry) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == monitor.displayId }) else {
                return nil
            }
            let included = content.windows.filter {
                shouldIncludeWindow(layer: $0.windowLayer, windowNumber: Int($0.windowID), registry: registry)
            }
            guard !included.isEmpty,
                  let config = makeConfiguration(
                      frame: frame, displayFrame: display.frame, backingScale: monitor.backingScale
                  )
            else { return nil }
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
}
