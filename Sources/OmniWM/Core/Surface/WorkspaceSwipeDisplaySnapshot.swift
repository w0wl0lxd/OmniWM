// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

protocol WorkspaceSwipePictureSource: Actor {
    func windows(in rect: CGRect) -> [UInt32]
    func image(in rect: CGRect, scale: CGFloat, windows: consuming [UInt32]) -> CGImage?
}

extension SkyLightSwipeCapture: WorkspaceSwipePictureSource {}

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

    static let framesPerSecond = 5
    static let refreshInterval = DispatchTimeInterval.milliseconds(1000 / framesPerSecond)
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

    @concurrent
    private nonisolated static func accessDenied() async -> Bool {
        !PrivacyAccess.allowsScreenCapture
    }

    static func capture(
        monitor: Monitor, frame: CGRect, registry: OwnedWindowRegistry, windowIds: Set<Int>
    ) async -> CGImage? {
        guard !windowIds.isEmpty, let worker = SkyLight.shared.workspaceSwipeCapture() else { return nil }
        let deadline = ContinuousClock.now.advanced(by: captureTimeout)
        var operation: Task<Void, Never>?
        defer { operation?.cancel() }
        let outcome = await WorkspaceSwipeSnapshotReply<CGImage>.outcome(until: deadline) { reply in
            operation = Task {
                let image = await capture(
                    monitor: monitor, frame: frame, registry: registry, worker: worker, permission: .shared,
                    windowIds: windowIds
                )
                reply(image, nil)
            }
        }
        return value(of: outcome)
    }

    static func capture(
        monitor: Monitor, frame: CGRect, registry: OwnedWindowRegistry,
        worker: some WorkspaceSwipePictureSource, permission: ScreenCapturePermissionMonitor = .shared,
        windowIds: Set<Int>
    ) async -> CGImage? {
        guard permission.isGranted, !Task.isCancelled,
              Key(monitor: monitor, frame: frame, workspace: nil).hasValidFrame
        else { return nil }
        let rect = ScreenCoordinateSpace.toWindowServer(rect: frame)
        var windows = await worker.windows(in: rect)
        guard !Task.isCancelled, permission.isGranted else { return nil }
        windows.removeAll { !windowIds.contains(Int($0)) || !registry.isCaptureEligible(windowNumber: Int($0)) }
        guard !windows.isEmpty else { return nil }
        let image = await worker.image(in: rect, scale: captureScale(monitor.backingScale), windows: consume windows)
        if image == nil, !Task.isCancelled {
            if await accessDenied(), !Task.isCancelled {
                permission.noteCaptureFailure(SkyLightWindowStream.StartFailure.denied)
            }
        }
        return image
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
