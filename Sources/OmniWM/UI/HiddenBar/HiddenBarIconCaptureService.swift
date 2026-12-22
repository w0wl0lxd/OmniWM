// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import ScreenCaptureKit
import Synchronization

struct CapturedIcon: Sendable {
    let image: CGImage
    let scale: CGFloat
}

enum HiddenBarIconCaptureService {
    static let captureDeadline: Duration = .milliseconds(500)

    private struct TimeoutTaskSlot: Sendable {
        var cancelled = false
        var task: Task<Void, Never>?

        mutating func store(_ newTask: Task<Void, Never>) -> Bool {
            guard !cancelled else { return false }
            task = newTask
            return true
        }

        mutating func cancelAndTake() -> Task<Void, Never>? {
            cancelled = true
            let existing = task
            task = nil
            return existing
        }
    }

    static func captureVisible(_ items: [ResolvedMenuBarItem]) async -> [MenuBarItemKey: CapturedIcon]? {
        guard !items.isEmpty else { return [:] }
        guard CGPreflightScreenCaptureAccess(), !Task.isCancelled else { return nil }
        guard let icons = await captureMenuBarBand(items) else {
            if !Task.isCancelled {
                FallbackFiringRecorder.shared.note(.capture, "hiddenBarVisibleCaptureFailed")
            }
            return nil
        }
        return icons
    }

    static func captureVisible(
        _ items: [ResolvedMenuBarItem],
        timeout: Duration,
        operation: @escaping @Sendable ([ResolvedMenuBarItem]) async -> [MenuBarItemKey: CapturedIcon]? = {
            await captureVisible($0)
        },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> [MenuBarItemKey: CapturedIcon]? {
        guard !items.isEmpty else { return [:] }
        let state = RunLoopResumeState<[MenuBarItemKey: CapturedIcon]?>()
        let timeoutSlot = Mutex(TimeoutTaskSlot())
        let cancelTimeout: @Sendable () -> Void = {
            timeoutSlot.withLock { $0.cancelAndTake() }?.cancel()
        }
        let captureTask = Task {
            defer { cancelTimeout() }
            let icons = await operation(items)
            state.takeContinuation(orStore: .success(icons))?.resume(returning: icons)
        }

        return try? await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (
                continuation: CheckedContinuation<[MenuBarItemKey: CapturedIcon]?, any Error>
            ) in
                if let pendingResult = state.install(continuation) {
                    cancelTimeout()
                    continuation.resume(with: pendingResult)
                    return
                }
                let timeoutTask = Task {
                    do {
                        try await sleep(timeout)
                    } catch {
                        return
                    }
                    let continuation = state.takeContinuation(orStore: .success(nil))
                    captureTask.cancel()
                    continuation?.resume(returning: nil)
                }
                if !timeoutSlot.withLock({ $0.store(timeoutTask) }) {
                    timeoutTask.cancel()
                }
            }
        } onCancel: {
            cancelTimeout()
            let continuation = state.takeContinuation(orStore: .failure(CancellationError()))
            captureTask.cancel()
            continuation?.resume(throwing: CancellationError())
        }
    }

    static func partitionItemsByDisplay<DisplayID: Hashable>(
        _ items: [ResolvedMenuBarItem],
        displays: [(id: DisplayID, frame: CGRect)]
    ) -> [DisplayID: [ResolvedMenuBarItem]] {
        var partitioned: [DisplayID: [ResolvedMenuBarItem]] = [:]
        for item in items where !item.bounds.isNull && item.bounds.width > 0 && item.bounds.height > 0 {
            guard let display = displays
                .map({ ($0.id, $0.frame.intersection(item.bounds)) })
                .filter({ !$0.1.isNull && !$0.1.isEmpty })
                .max(by: { $0.1.width * $0.1.height < $1.1.width * $1.1.height })?
                .0
            else { continue }
            partitioned[display, default: []].append(item)
        }
        return partitioned
    }

    private static func captureMenuBarBand(
        _ items: [ResolvedMenuBarItem]
    ) async -> [MenuBarItemKey: CapturedIcon]? {
        guard !Task.isCancelled,
              let content = try? await SCShareableContent.excludingDesktopWindows(
                  false,
                  onScreenWindowsOnly: false
              )
        else { return nil }

        let displaysByID = Dictionary(content.displays.map { ($0.displayID, $0) }) { first, _ in first }
        let partitioned = partitionItemsByDisplay(
            items,
            displays: content.displays.map { ($0.displayID, $0.frame) }
        )
        guard !partitioned.isEmpty else { return nil }

        var result: [MenuBarItemKey: CapturedIcon] = [:]
        for (displayID, displayItems) in partitioned {
            guard !Task.isCancelled,
                  let display = displaysByID[displayID],
                  let displayIcons = await captureDisplayMenuBarBand(
                      display: display,
                      items: displayItems,
                      windows: content.windows
                  )
            else { return nil }
            result.merge(displayIcons) { _, new in new }
        }
        return result
    }

    private static func captureDisplayMenuBarBand(
        display: SCDisplay,
        items: [ResolvedMenuBarItem],
        windows: [SCWindow]
    ) async -> [MenuBarItemKey: CapturedIcon]? {
        let bounds = items.map(\.bounds)
        let union = bounds.reduce(CGRect.null) { $0.union($1) }
        guard !union.isNull, union.width > 0, union.height > 0 else { return nil }

        let window = windows.lazy.filter {
            isMenuBarHostingWindow(
                bundleIdentifier: $0.owningApplication?.bundleIdentifier,
                layer: $0.windowLayer,
                frame: $0.frame,
                displayFrame: display.frame,
                itemBounds: union
            )
        }.max { $0.windowID < $1.windowID }
        guard let window else { return nil }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        guard let configuration = streamConfiguration(for: window.frame, scale: scale),
              !Task.isCancelled,
              let composite = try? await SCScreenshotManager.captureImage(
                  contentFilter: filter,
                  configuration: configuration
              ),
              !Task.isCancelled
        else { return nil }

        return cropIcons(items: items, bounds: bounds, composite: composite, hostFrame: window.frame, scale: scale)
    }

    private static func cropIcons(
        items: [ResolvedMenuBarItem],
        bounds: [CGRect],
        composite: CGImage,
        hostFrame: CGRect,
        scale: CGFloat
    ) -> [MenuBarItemKey: CapturedIcon]? {
        var result: [MenuBarItemKey: CapturedIcon] = [:]
        let rects = cropRects(bounds: bounds, union: hostFrame, scale: scale)
        let imageBounds = CGRect(x: 0, y: 0, width: composite.width, height: composite.height)
        for (item, rect) in zip(items, rects) {
            guard !Task.isCancelled else { return nil }
            let rect = rect.intersection(imageBounds)
            guard !rect.isNull, !rect.isEmpty,
                  let cropped = isolatedCrop(composite, to: rect),
                  !isEffectivelyTransparent(cropped)
            else { continue }
            result[item.key] = CapturedIcon(image: cropped, scale: scale)
        }
        return result
    }

    private static func streamConfiguration(for frame: CGRect, scale: CGFloat) -> SCStreamConfiguration? {
        let pixelWidth = frame.width * scale
        let pixelHeight = frame.height * scale
        guard scale.isFinite, scale > 0, pixelWidth.isFinite, pixelHeight.isFinite,
              pixelWidth >= 1, pixelHeight >= 1
        else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.width = Int(pixelWidth.rounded())
        configuration.height = Int(pixelHeight.rounded())
        return configuration
    }

    static func isolatedCrop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        guard let cropped = image.cropping(to: rect),
              let context = CGContext(
                  data: nil,
                  width: cropped.width,
                  height: cropped.height,
                  bitsPerComponent: 8,
                  bytesPerRow: cropped.width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        return context.makeImage()
    }

    static func isMenuBarHostingWindow(
        bundleIdentifier: String?,
        layer: Int,
        frame: CGRect,
        displayFrame: CGRect,
        itemBounds: CGRect
    ) -> Bool {
        bundleIdentifier == "com.apple.MenuBarAgent"
            && layer == Int(CGWindowLevelForKey(.mainMenuWindow))
            && frame.minX == displayFrame.minX
            && frame.minY == displayFrame.minY
            && frame.width == displayFrame.width
            && frame.height > 0
            && frame.height <= 48
            && frame.contains(itemBounds)
    }

    static func cropRects(bounds: [CGRect], union: CGRect, scale: CGFloat) -> [CGRect] {
        guard scale.isFinite, scale > 0, union.origin.x.isFinite, union.origin.y.isFinite else {
            return Array(repeating: .null, count: bounds.count)
        }
        return bounds.map { rect in
            guard rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.size.hasFinitePositiveDimensions()
            else { return .null }
            return CGRect(
                x: (rect.origin.x - union.origin.x) * scale,
                y: (rect.origin.y - union.origin.y) * scale,
                width: rect.width * scale,
                height: rect.height * scale
            ).integral
        }
    }

    static func isEffectivelyTransparent(_ image: CGImage) -> Bool {
        guard image.width > 0, image.height > 0 else { return true }
        switch image.alphaInfo {
        case .none,
             .noneSkipFirst,
             .noneSkipLast:
            return false
        default:
            break
        }
        var pixel: [UInt8] = [0, 0, 0, 0]
        pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel[3] == 0
    }
}
