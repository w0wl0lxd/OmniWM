// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

final class NiriLayoutEngine {
    enum NewContainerSizingPolicy {
        case workspaceDefault
        case inheritSource
    }

    static let defaultPresetContainerPrimarySpanValues: [CGFloat] = [1.0 / 3.0, 0.5, 2.0 / 3.0]
    static let defaultPresetContainerPrimarySpans: [PresetSize] = defaultPresetContainerPrimarySpanValues
        .map { .proportion($0) }
    static let defaultPresetWindowSecondarySpanValues: [CGFloat] = [1.0 / 3.0, 0.5, 2.0 / 3.0]
    static let defaultPresetWindowSecondarySpans: [PresetSize] = defaultPresetWindowSecondarySpanValues
        .map { .proportion($0) }
    static let presetMatchTolerance: CGFloat = 0.001

    var monitors: [Monitor.ID: NiriMonitor] = [:]
    var withheldDisplays: [ExternalDisplayBounds] = []
    var placementContexts: [HiddenPlacementMonitorContext] = []

    var states: [WorkspaceDescriptor.ID: NiriWorkspaceState] = [:]

    var layoutPool = LayoutResult(frames: [:], hiddenHandles: [:])
    var preparedColumnPool: [NiriPreparedLayoutColumn] = []

    private(set) var axisSolveConfigurationRevision: UInt64 = 0

    var excludedTokensByWorkspace: [WorkspaceDescriptor.ID: Set<WindowToken>] = [:]
    var widthPresetRecheckWorkspaces: Set<WorkspaceDescriptor.ID> = [] {
        didSet { hasWidthPresetRechecks = !widthPresetRecheckWorkspaces.isEmpty }
    }

    private(set) var hasWidthPresetRechecks = false

    var visibleContainerCount: Int
    var infiniteLoop: Bool

    var centerFocusedColumn: CenterFocusedColumn = .never

    var alwaysCenterSingleColumn: Bool = false

    var singleWindowFit: SingleWindowFit = .fullScreen

    var edgeOverscroll: NiriEdgeOverscroll = .disabled

    var shrinkToFit = false

    var edgePicturesAvailable = true

    var renderStyle: NiriRenderStyle = .default

    var interactiveResize: InteractiveResize?
    var interactiveMove: InteractiveMove?
    var openingWindows: Set<WindowToken> = []
    var fullSpanViewportRestoreCount = 0
    var initialPlacements: [WindowToken: NiriInitialPlacement] = [:]
    var liveColumnMove: LiveColumnMove?
    var liveStackDrop: LiveColumnMove.StackDrop?

    var stripGlides: [WindowToken: StripGlide] = [:]

    var resizeConfiguration = ResizeConfiguration.default
    var moveConfiguration = MoveConfiguration.default
    var liveHoverDelay = MoveConfiguration.liveHoverDelay
    var liveCentreStackDelay = MoveConfiguration.liveCentreStackDelay

    var windowMovementAnimationConfig: SpringConfig = .niriWindowMovement
    var animationClock: AnimationClock?
    var sampleClock: ((WorkspaceDescriptor.ID) -> TimeInterval)?
    var onFullscreenChange: ((WindowToken, Bool) -> Void)? {
        didSet {
            for state in states.values { state.onFullscreenChange = onFullscreenChange }
        }
    }

    var isMutationSanctioned = true

    func assertSanctionedMutation(_ operation: StaticString = #function) {
        assert(
            isMutationSanctioned,
            "\(operation) mutated the Niri layout tree outside a sanctioned WorldStore scope"
        )
    }

    func cancelInteractions(in workspaceId: WorkspaceDescriptor.ID) {
        if interactiveMove?.workspaceId == workspaceId {
            interactiveMoveCancel()
        }
        if interactiveResize?.workspaceId == workspaceId {
            clearInteractiveResize()
        }
        if let live = liveColumnMove, live.workspaceId == workspaceId {
            restoreWidenedLiveColumn(live.carry?.widenedColumn)
            releaseLiveLandingState(of: live)
            endLiveColumnMove()
        }
        if liveStackDrop?.workspaceId == workspaceId {
            endLiveStackDrop()
        }
    }

    func cancelInteractions(for windowIds: Set<NodeId>, in workspaceId: WorkspaceDescriptor.ID) {
        if let move = interactiveMove,
           move.workspaceId == workspaceId,
           windowIds.contains(move.windowId)
        {
            interactiveMoveCancel()
        }
        if let resize = interactiveResize,
           resize.workspaceId == workspaceId,
           windowIds.contains(resize.windowId)
        {
            clearInteractiveResize()
        }
        if let live = liveColumnMove,
           live.workspaceId == workspaceId,
           windowIds.contains(live.windowId)
        {
            restoreWidenedLiveColumn(live.carry?.widenedColumn)
            releaseLiveLandingState(of: live)
            endLiveColumnMove()
        }
        if let drop = liveStackDrop,
           drop.workspaceId == workspaceId,
           windowIds.contains(drop.windowId)
        {
            endLiveStackDrop()
        }
    }

    var presetContainerPrimarySpans: [PresetSize] = NiriLayoutEngine.defaultPresetContainerPrimarySpans
    var presetWindowSecondarySpans: [PresetSize] = NiriLayoutEngine.defaultPresetWindowSecondarySpans {
        didSet {
            if oldValue != presetWindowSecondarySpans {
                axisSolveConfigurationRevision &+= 1
            }
        }
    }

    var policies = NiriStripPolicies()

    var hasSetEdgePeekCaps = false
    var edgePeeksPossible = false

    var edgePeekShare: CGFloat? {
        didSet { refreshEdgePeeksPossible() }
    }

    var defaultContainerPrimarySpan: CGFloat? = 0.5

    init(visibleContainerCount: Int = 2, infiniteLoop: Bool = false) {
        self.visibleContainerCount = max(1, min(5, visibleContainerCount))
        self.infiniteLoop = infiniteLoop
    }

    func ensureState(for workspaceId: WorkspaceDescriptor.ID) -> NiriWorkspaceState {
        if let existing = states[workspaceId] {
            return existing
        }
        let state = NiriWorkspaceState(workspaceId: workspaceId)
        state.onFullscreenChange = onFullscreenChange
        state.root.sampleLead = { [weak self] in self?.sampleLead(in: workspaceId) ?? 0 }
        states[workspaceId] = state
        return state
    }

    func ensureRoot(for workspaceId: WorkspaceDescriptor.ID) -> NiriRoot {
        ensureState(for: workspaceId).root
    }

    func claimEmptyColumnIfWorkspaceEmpty(in root: NiriRoot) -> NiriContainer? {
        guard root.allWindows.isEmpty else { return nil }

        let emptyColumns = root.columns.filter(\.children.isEmpty)
        guard let target = emptyColumns.first else { return nil }

        for column in emptyColumns.dropFirst() {
            column.remove()
        }

        return target
    }

    func removeEmptyColumnsIfWorkspaceEmpty(in root: NiriRoot) {
        guard root.allWindows.isEmpty else { return }

        let emptyColumns = root.columns.filter(\.children.isEmpty)
        for column in emptyColumns {
            column.remove()
        }
    }

    func root(for workspaceId: WorkspaceDescriptor.ID) -> NiriRoot? {
        states[workspaceId]?.root
    }

    func columns(in workspaceId: WorkspaceDescriptor.ID) -> [NiriContainer] {
        root(for: workspaceId)?.columns ?? []
    }

    struct SingleWindowLayoutContext {
        let container: NiriContainer
        let window: NiriWindow
        let fit: SingleWindowFit
    }

    func singleWindowLayoutContext(
        in workspaceId: WorkspaceDescriptor.ID,
        excluding excludedTokens: Set<WindowToken>? = nil
    ) -> SingleWindowLayoutContext? {
        let fit = effectiveSingleWindowFit(in: workspaceId)
        guard fit.mode != .containerPrimarySpan else {
            return nil
        }

        let effectiveExcludedTokens = excludedTokens ?? projectionExclusions(in: workspaceId)
        var occupiedColumn: NiriContainer?
        for column in columns(in: workspaceId)
            where column.windowNodes.contains(where: { !effectiveExcludedTokens.contains($0.token) })
        {
            guard occupiedColumn == nil else { return nil }
            occupiedColumn = column
        }
        guard let column = occupiedColumn, !column.isTabbed else {
            return nil
        }

        var projectedWindow: NiriWindow?
        for candidate in column.windowNodes where !effectiveExcludedTokens.contains(candidate.token) {
            guard projectedWindow == nil else { return nil }
            projectedWindow = candidate
        }
        guard let window = projectedWindow, window.sizingMode == .normal else {
            return nil
        }

        return SingleWindowLayoutContext(
            container: column,
            window: window,
            fit: fit
        )
    }

    func wrapIndex(_ idx: Int, total: Int, in workspaceId: WorkspaceDescriptor.ID) -> Int? {
        guard total > 0 else { return nil }
        if effectiveInfiniteLoop(in: workspaceId) {
            let modulo = total
            return ((idx % modulo) + modulo) % modulo
        } else {
            return (idx >= 0 && idx < total) ? idx : nil
        }
    }

    func findNode(by id: NodeId, in workspaceId: WorkspaceDescriptor.ID) -> NiriNode? {
        root(for: workspaceId)?.findNode(by: id)
    }

    func findNode(for handle: WindowHandle, in workspaceId: WorkspaceDescriptor.ID) -> NiriWindow? {
        findNode(for: handle.token, in: workspaceId)
    }

    func isWindowFullscreen(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        states[workspaceId]?.nodesByToken[token]?.isFullscreen ?? false
    }

    func column(of node: NiriNode) -> NiriContainer? {
        var current = node
        while let parent = current.parent {
            if parent is NiriRoot {
                return current as? NiriContainer
            }
            current = parent
        }
        return nil
    }

    func columnIndex(of column: NiriNode, in workspaceId: WorkspaceDescriptor.ID) -> Int? {
        columns(in: workspaceId).firstIndex { $0 === column }
    }

    func activateWindow(_ nodeId: NodeId, in workspaceId: WorkspaceDescriptor.ID) {
        assertSanctionedMutation()
        guard let node = findNode(by: nodeId, in: workspaceId),
              let col = column(of: node),
              let idx = col.windowNodes.firstIndex(where: { $0.id == nodeId })
        else { return }
        col.setActiveTileIdx(idx)
        updateTabbedColumnVisibility(column: col)
    }

    func columnX(at index: Int, columns: [NiriContainer], gaps: CGFloat) -> CGFloat {
        var x: CGFloat = 0
        for i in 0 ..< index where i < columns.count {
            x += columns[i].cachedWidth + gaps
        }
        return x
    }

    func findColumn(containing window: NiriWindow, in workspaceId: WorkspaceDescriptor.ID) -> NiriContainer? {
        guard let col = column(of: window),
              let root = col.parent as? NiriRoot,
              self.root(for: workspaceId)?.id == root.id else { return nil }
        return col
    }
}

extension NiriLayoutEngine {
    func updateConfiguration(
        visibleContainerCount: Int? = nil,
        infiniteLoop: Bool? = nil,
        centerFocusedColumn: CenterFocusedColumn? = nil,
        alwaysCenterSingleColumn: Bool? = nil,
        singleWindowFit: SingleWindowFit? = nil,
        edgeOverscroll: NiriEdgeOverscroll? = nil,
        presetContainerPrimarySpans: [PresetSize]? = nil,
        defaultContainerPrimarySpan: CGFloat?? = nil,
        shrinkToFit: Bool? = nil,
        edgePeekShare: CGFloat?? = nil
    ) {
        assertSanctionedMutation()
        if let shrinkToFit {
            self.shrinkToFit = shrinkToFit
        }
        if let edgePeekShare {
            self.edgePeekShare = edgePeekShare
        }
        if let max = visibleContainerCount {
            self.visibleContainerCount = max.clamped(to: 1 ... 5)
        }
        if let loop = infiniteLoop {
            self.infiniteLoop = loop
        }
        if let center = centerFocusedColumn {
            self.centerFocusedColumn = center
        }
        if let centerSingle = alwaysCenterSingleColumn {
            self.alwaysCenterSingleColumn = centerSingle
        }
        if let edgeOverscroll {
            self.edgeOverscroll = edgeOverscroll
        }
        if let singleWindowFit {
            self.singleWindowFit = singleWindowFit
        }
        // Double optional distinguishes "no config change" from "set Auto/nil".
        if let defaultContainerPrimarySpan {
            self.defaultContainerPrimarySpan = defaultContainerPrimarySpan?.clamped(to: 0.05 ... 1.0)
        }

        if let presets = presetContainerPrimarySpans, !presets.isEmpty {
            self.presetContainerPrimarySpans = presets
            resetAllPresetWidthIndices()
        }
    }

    private func resetAllPresetWidthIndices() {
        for state in states.values {
            for child in state.root.children {
                if let column = child as? NiriContainer {
                    column.presetWidthIdx = nil
                }
            }
        }
    }
}
