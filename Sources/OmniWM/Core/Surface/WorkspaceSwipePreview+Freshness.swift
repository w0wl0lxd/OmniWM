// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension WorkspaceSwipePreview {
    nonisolated static let defaultFreshnessTTL: TimeInterval = 5
    nonisolated static let destinationAgeLimit: TimeInterval = 30
    static let slowSnapshotDelay: Duration = .milliseconds(200)
    static let outdatedDestinationDelay: Duration = .milliseconds(16)

    enum PictureAge: Int, Comparable {
        case fresh, older, outdated

        init(capturedAt: TimeInterval?, now: TimeInterval, isDirty: Bool, freshFor ttl: TimeInterval) {
            guard let capturedAt, now - capturedAt < WorkspaceSwipePreview.destinationAgeLimit else {
                self = .outdated
                return
            }
            self = !isDirty && now - capturedAt < ttl ? .fresh : .older
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    struct Freshness {
        let token: WindowToken
        weak var frame: OverviewPreviewFrame?
        let size: CGSize?
        let capturedAt: TimeInterval
        var isDirty = false
        var needsBlur = true
    }

    struct SnapshotState {
        var monitor: Monitor?
        var capturedAt: TimeInterval?
        var isIdle = false
        var isDirty = false
        var isSlow = false
        var unplacedWindowIds: Set<Int> = []

        @MainActor
        func windowIds(for items: [Item]) -> Set<Int> {
            unplacedWindowIds.union(items.lazy.map(\.token.windowId))
        }
    }

    func markDirty(handles: some Sequence<WindowHandle>) {
        for handle in handles {
            freshness[handle]?.isDirty = true
        }
    }

    func markDirty(windowId: Int) {
        markDirty(handles: freshness.keys.filter { $0.token.windowId == windowId })
    }

    func markAllDirty() {
        markDirty(handles: Array(freshness.keys))
    }

    func invalidateSourceSnapshot() {
        guard panel == nil else { return }
        if snapshotState.isIdle {
            dropSourceSnapshot()
        } else if sourceSnapshot != nil {
            recaptureSource()
        } else {
            snapshotState.isDirty = sourceSnapshotTask != nil
        }
    }

    var hasStaleContactCapture: Bool {
        panel == nil && sourceSnapshotTask != nil && snapshotState.isDirty
    }

    var hasExpiredSnapshot: Bool {
        sourceSnapshot != nil && !hasFreshSnapshot
    }

    func dropExpiredIdleSource() {
        guard panel == nil, snapshotState.isIdle, hasExpiredSnapshot else { return }
        dropSourceSnapshot()
    }

    func captureIdleSourceIfStale(
        for items: [Item], monitor: Monitor, workingFrame: CGRect? = nil, sourceWorkspace: WorkspaceDescriptor.ID?,
        unplacedWindowIds: Set<Int> = []
    ) {
        let key = WorkspaceSwipeDisplaySnapshot.Key(monitor: monitor, frame: workingFrame, workspace: sourceWorkspace)
        guard panel == nil, sourceSnapshotTask == nil || snapshotKey != key,
              !hasFreshSource(for: items, key: key, needsSnapshot: !unplacedWindowIds.isEmpty)
        else { return }
        captureSource(
            monitor: monitor, workingFrame: workingFrame, sourceWorkspace: sourceWorkspace,
            items: items, unplacedWindowIds: unplacedWindowIds
        )
        snapshotState.isIdle = snapshotKey == key
    }

    func claimFreshSource(
        for items: [Item], monitor: Monitor, workingFrame: CGRect? = nil, sourceWorkspace: WorkspaceDescriptor.ID?,
        needsSnapshot: Bool = false
    ) -> Bool {
        guard panel == nil else { return false }
        let key = WorkspaceSwipeDisplaySnapshot.Key(monitor: monitor, frame: workingFrame, workspace: sourceWorkspace)
        let isCapturing = snapshotKey == key && sourceSnapshotTask != nil
        if !isCapturing, snapshotKey != key || !hasFreshSnapshot { dropSourceSnapshot() }
        guard hasFreshSource(for: items, key: key, needsSnapshot: needsSnapshot) else { return false }
        if isCapturing { dropSourceSnapshot() }
        return true
    }

    func pictureAge(of items: [Item], monitor: Monitor, workingFrame: CGRect? = nil) -> PictureAge {
        let key = WorkspaceSwipeDisplaySnapshot.Key(monitor: monitor, frame: workingFrame, workspace: nil)
        let scale = sessionScale?.windows ?? key.scale
        return items.reduce(.fresh) { oldest, item in
            guard item.frame.intersects(key.frame) else { return oldest }
            return max(oldest, pictureAge(of: item, scale: scale))
        }
    }

    func pictureAge(of item: Item, scale: CGFloat) -> PictureAge {
        guard let state = freshness[item.handle], state.token == item.token,
              let frame = state.frame, capture.previewCache[item.handle]?.frame === frame,
              frame.covers(item.captureRequest(backingScale: scale))
        else { return .outdated }
        return PictureAge(capturedAt: state.capturedAt, now: now(), isDirty: state.isDirty, freshFor: freshnessTTL)
    }

    func fadesNextPicture(of handle: WindowHandle) -> Bool {
        guard isVisible, contents[handle] != nil else { return false }
        let state = freshness[handle]
        return PictureAge(
            capturedAt: state?.capturedAt, now: now(), isDirty: state?.isDirty != false, freshFor: freshnessTTL
        ) != .fresh
    }

    func needsRefresh(_ request: OverviewPreviewRequest) -> Bool {
        capture.preview(satisfying: request) == nil || !isFresh(request.handle)
    }

    func noteRequestedSizes(for items: [Item]) {
        var sizes: [WindowHandle: CGSize] = [:]
        for item in items {
            let previous = sizes[item.handle] ?? .zero
            sizes[item.handle] = CGSize(
                width: max(previous.width, item.frame.width), height: max(previous.height, item.frame.height)
            )
        }
        requestedSizes.merge(sizes) { _, latest in latest }
    }

    func hasResized(_ handle: WindowHandle) -> Bool {
        guard let captured = freshness[handle]?.size, let requested = requestedSizes[handle] else { return false }
        return abs(captured.width - requested.width) > 1 || abs(captured.height - requested.height) > 1
    }

    func noteArrival(_ frame: OverviewPreviewFrame?, for handle: WindowHandle) {
        guard let frame, !isReconciling else {
            freshness[handle] = nil
            return
        }
        let cachedBlur = freshness[handle].flatMap { !$0.isDirty && $0.token == handle.token ? $0.needsBlur : nil }
        let needsBlur = cachedBlur
            ?? WorkspaceSwipePictureLook(surface: frame.surface, contentsRect: frame.contentsRect)?.needsBlur
            ?? true
        freshness[handle] = Freshness(
            token: handle.token, frame: frame, size: requestedSizes[handle], capturedAt: now(), needsBlur: needsBlur
        )
    }

    private var hasFreshSnapshot: Bool {
        guard sourceSnapshot != nil, let capturedAt = snapshotState.capturedAt else { return false }
        return now() - capturedAt < freshnessTTL
    }

    private func hasFreshSource(
        for items: [Item], key: WorkspaceSwipeDisplaySnapshot.Key, needsSnapshot: Bool
    ) -> Bool {
        if snapshotKey == key, hasFreshSnapshot { return true }
        return !needsSnapshot && items.allSatisfy { !$0.frame.intersects(key.frame) || isFresh($0.handle) }
    }

    private func isFresh(_ handle: WindowHandle) -> Bool {
        guard let state = freshness[handle], state.token == handle.token, !state.isDirty,
              let frame = state.frame, capture.previewCache[handle]?.frame === frame
        else { return false }
        return now() - state.capturedAt < freshnessTTL
    }
}
