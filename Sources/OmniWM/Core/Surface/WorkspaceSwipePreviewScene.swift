// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePreview {
    struct SourceSnapshot: Sendable {
        let key: WorkspaceSwipeDisplaySnapshot.Key
        let image: CGImage
        let reservation: PreviewCaptureCoordinator.Reservation
    }

    struct Scene {
        let key: WorkspaceSwipeDisplaySnapshot.Key
        let monitorFrame: CGRect
        let source: [Item]
        let destination: [Item]
        var windowScale: CGFloat

        init(
            source: [Item], destination: [Item], monitor: Monitor, workingFrame: CGRect?,
            sourceWorkspace: WorkspaceDescriptor.ID?
        ) {
            let key = WorkspaceSwipeDisplaySnapshot.Key(
                monitor: monitor,
                frame: workingFrame,
                workspace: sourceWorkspace
            )
            self.key = key
            monitorFrame = monitor.frame
            self.source = source.filter { $0.frame.intersects(key.frame) }
            self.destination = destination.filter { $0.frame.intersects(key.frame) }
            windowScale = key.scale
        }

        var sharpBytes: Int {
            var bytes = key.estimatedBytes
            var sizes: [WindowHandle: CGSize] = [:]
            for item in source + destination {
                let previous = sizes[item.handle] ?? .zero
                sizes[item.handle] = CGSize(
                    width: max(previous.width, item.frame.width), height: max(previous.height, item.frame.height)
                )
            }
            for size in sizes.values {
                let cost = WorkspaceSwipeDisplaySnapshot.estimatedBytes(
                    of: CGRect(origin: .zero, size: size), scale: key.scale
                )
                guard cost <= Int.max - bytes else { return .max }
                bytes += cost
            }
            return bytes
        }

        func requests(for items: [Item], scale: CGFloat? = nil) -> [OverviewPreviewRequest] {
            items.compactMap {
                guard $0.handle.token == $0.token else { return nil }
                return $0.captureRequest(backingScale: scale ?? windowScale)
            }
        }
    }

    struct Item {
        let handle: WindowHandle
        let token: WindowToken
        let frame: CGRect
        let floating: Bool
        let focusRank: Int?

        init(handle: WindowHandle, frame: CGRect, floating: Bool = false, focusRank: Int? = nil) {
            self.floating = floating
            self.focusRank = focusRank
            self.handle = handle
            token = handle.token
            self.frame = frame
        }

        func captureRequest(backingScale: CGFloat) -> OverviewPreviewRequest {
            let pixels = WorkspaceSwipeDisplaySnapshot.pixelSize(
                of: frame, scale: WorkspaceSwipeDisplaySnapshot.captureScale(backingScale)
            )
            return OverviewPreviewRequest(
                handle: handle,
                pixelWidth: pixels.width,
                pixelHeight: pixels.height
            )
        }
    }
}
