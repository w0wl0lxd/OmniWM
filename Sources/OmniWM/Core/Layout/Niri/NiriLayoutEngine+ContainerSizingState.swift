// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension NiriLayoutEngine {
    func resolvedContainerResetPrimarySpan(
        in workspaceId: WorkspaceDescriptor.ID
    ) -> (proportion: CGFloat, presetWidthIdx: Int?) {
        resolvedContainerResetPrimarySpan(for: monitorContaining(workspace: workspaceId))
    }

    func resolvedContainerResetPrimarySpan(
        for monitorId: Monitor.ID?
    ) -> (proportion: CGFloat, presetWidthIdx: Int?) {
        let settings = monitorId.map(effectiveSettings(for:)) ?? globalResolvedSettings()
        if settings.defaultContainerPrimarySpan == nil, !settings.fitsVisibleContainerCount,
           case let .proportion(span)? = presetContainerPrimarySpans.first?.kind
        {
            return (span, 0)
        }
        return configuredContainerResetPrimarySpan(settings)
    }

    func configuredContainerResetPrimarySpan(
        in workspaceId: WorkspaceDescriptor.ID
    ) -> (proportion: CGFloat, presetWidthIdx: Int?) {
        configuredContainerResetPrimarySpan(effectiveSettings(in: workspaceId))
    }

    private func configuredContainerResetPrimarySpan(
        _ settings: ResolvedNiriSettings
    ) -> (proportion: CGFloat, presetWidthIdx: Int?) {
        if let defaultSpan = settings.defaultContainerPrimarySpan {
            let span = CGFloat(defaultSpan)
            return (span, matchingPresetIndex(for: span))
        }
        return (1.0 / CGFloat(settings.visibleContainerCount), nil)
    }

    func initialContainerSizingState(for proportion: CGFloat) -> NiriContainerSizingState {
        precondition(proportion.isFinite && (0.05 ... 1.0).contains(proportion))
        return initialContainerSizingState(
            for: proportion,
            presetWidthIndex: matchingPresetIndex(for: proportion)
        )
    }

    private func initialContainerSizingState(
        for proportion: CGFloat,
        presetWidthIndex: Int?
    ) -> NiriContainerSizingState {
        NiriContainerSizingState(
            width: .proportion(proportion),
            presetWidthIndex: presetWidthIndex,
            isFullWidth: false,
            savedWidth: nil,
            hasManualSingleWindowWidthOverride: false,
            height: .proportion(proportion),
            isFullHeight: false,
            savedHeight: nil,
            hasManualSingleWindowHeightOverride: false
        )
    }

    func containerSizingState(
        for token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriContainerSizingState? {
        guard let window = states[workspaceId]?.nodesByToken[token],
              let column = window.parent as? NiriContainer
        else {
            return nil
        }
        return containerSizingState(for: column)
    }

    func applyContainerSizingState(_ state: NiriContainerSizingState, to column: NiriContainer) {
        column.width = state.width
        column.presetWidthIdx = state.presetWidthIndex
        column.isFullWidth = state.isFullWidth
        column.savedWidth = state.savedWidth
        column.hasManualSingleWindowWidthOverride = state.hasManualSingleWindowWidthOverride
        column.height = state.height
        column.isFullHeight = state.isFullHeight
        column.savedHeight = state.savedHeight
        column.hasManualSingleWindowHeightOverride = state.hasManualSingleWindowHeightOverride
        column.cachedWidth = 0
        column.cachedHeight = 0
        column.widthAnimation = nil
        column.targetWidth = nil
        column.heightAnimation = nil
        column.targetHeight = nil
    }

    func initializeNewContainerSizing(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        initialState: NiriContainerSizingState? = nil
    ) {
        if let initialState {
            applyContainerSizingState(initialState, to: column)
            return
        }
        let resolvedWidth = resolvedContainerResetPrimarySpan(in: workspaceId)
        applyContainerSizingState(
            initialContainerSizingState(
                for: resolvedWidth.proportion,
                presetWidthIndex: resolvedWidth.presetWidthIdx
            ),
            to: column
        )
    }

    func copyContainerSizingState(from sourceColumn: NiriContainer, to targetColumn: NiriContainer) {
        applyContainerSizingState(containerSizingState(for: sourceColumn), to: targetColumn)
    }

    func containerSizingState(for column: NiriContainer) -> NiriContainerSizingState {
        NiriContainerSizingState(
            width: column.width,
            presetWidthIndex: column.presetWidthIdx,
            isFullWidth: column.isFullWidth,
            savedWidth: column.savedWidth,
            hasManualSingleWindowWidthOverride: column.hasManualSingleWindowWidthOverride,
            height: column.height,
            isFullHeight: column.isFullHeight,
            savedHeight: column.savedHeight,
            hasManualSingleWindowHeightOverride: column.hasManualSingleWindowHeightOverride
        )
    }

    private func matchingPresetIndex(for width: CGFloat) -> Int? {
        presetContainerPrimarySpans.firstIndex { preset in
            guard case let .proportion(presetWidth) = preset.kind else { return false }
            return abs(presetWidth - width) <= Self.presetMatchTolerance
        }
    }
}
