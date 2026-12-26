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

    struct Picture: Sendable {
        let image: CGImage
        let windowFrames: [CGRect]
    }

    static let captureTimeout: Duration = .seconds(2)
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
        isAboveDesktop(layer: layer)
            && registry.isCaptureEligible(windowNumber: windowNumber)
    }

    nonisolated static func isAboveDesktop(layer: Int) -> Bool {
        layer >= Int(CGWindowLevelForKey(.normalWindow))
    }

    nonisolated static func maskedFrames(_ frames: [CGRect], in frame: CGRect, display: CGRect) -> [CGRect] {
        frames.filter { $0.intersects(frame) && !$0.contains(display) }
    }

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
        PreviewCaptureFormat.configure(config)
        config.ignoreShadowsDisplay = false
        return config
    }

    static func capture(
        monitor: Monitor, frame: CGRect, registry: OwnedWindowRegistry, windowIds: Set<Int>
    ) async -> Picture? {
        guard !windowIds.isEmpty else { return nil }
        let deadline = ContinuousClock.now.advanced(by: captureTimeout)
        let contentOutcome = await WorkspaceSwipeSnapshotReply<SCShareableContent>.outcome(until: deadline) { reply in
            SCShareableContent
                .getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { @Sendable content, error in
                    reply(content, error)
                }
        }
        guard let content = value(of: contentOutcome), !Task.isCancelled,
              let display = content.displays.first(where: { $0.displayID == monitor.displayId })
        else { return nil }
        let windows = content.windows.filter { window in
            let number = Int(window.windowID)
            guard windowIds.contains(number),
                  shouldIncludeWindow(layer: window.windowLayer, windowNumber: number, registry: registry)
            else { return false }
            let visible = ScreenCoordinateSpace.toAppKit(rect: window.frame).intersection(frame)
            return !visible.isNull && visible.width > 1 && visible.height > 1
        }
        guard !windows.isEmpty,
              let config = makeConfiguration(
                  frame: frame, displayFrame: display.frame, backingScale: monitor.backingScale
              )
        else { return nil }
        let filter = SCContentFilter(display: display, including: windows)
        let imageOutcome = await WorkspaceSwipeSnapshotReply<CGImage>.outcome(until: deadline) { reply in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { @Sendable image, error in
                reply(image, error)
            }
        }
        return value(of: imageOutcome).map { image in
            Picture(image: image, windowFrames: maskedFrames(
                windows.map { ScreenCoordinateSpace.toAppKit(rect: $0.frame) }, in: frame, display: monitor.frame
            ))
        }
    }

    static func value<Value>(of outcome: WorkspaceSwipeSnapshotOutcome<Value>) -> Value? {
        switch outcome {
        case let .value(value):
            return value
        case let .failed(error):
            if let error { ScreenCapturePermissionMonitor.shared.noteCaptureFailure(error) }
            FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeSnapshotException")
        case .timedOut:
            FallbackFiringRecorder.shared.note(.capture, "workspaceSwipeSnapshotTimeout")
        case .cancelled:
            break
        }
        return nil
    }
}
