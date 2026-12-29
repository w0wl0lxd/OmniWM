// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension NiriLayoutEngine {
    func applyContainerHeight(
        _ column: NiriContainer,
        height newHeight: ProportionalSize,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        cancelInteractiveResize(for: column, in: context.workspaceId)

        column.recordSpanBeforeFull(reaching: newHeight, horizontal: false)
        column.height = newHeight
        column.isFullHeight = false
        column.savedHeight = nil
        column.hasManualSingleWindowHeightOverride = true
        column.animateHeightTo(
            newHeight: column.resolvedHeightPixels(
                newHeight,
                availableSpan: context.workingFrame.height,
                gaps: context.gaps,
                contentInset: tabHeightInset(for: column)
            ),
            clock: animationClock,
            config: context.motion.scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: context.workspaceId),
            animated: context.motion.animationsEnabled
        )

        let verticalContext = context.oriented(.vertical)
        guard isViewportAnchor(column, in: context.workspaceId, state: state) else { return }
        ensureContainerSelectionVisible(column, context: verticalContext, state: &state)
        recoverSettledCoverage(context: verticalContext, state: &state)
    }

    func toggleContainerHeight(
        _ column: NiriContainer,
        forwards: Bool,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let contentInset = tabHeightInset(for: column)
        let currentHeight = column.currentHeightForSizing(
            workingAreaHeight: context.workingFrame.height,
            gaps: context.gaps,
            contentInset: contentInset
        )
        let candidateIndex = column.nextHeightPresetIndex(
            forwards: forwards,
            currentHeight: currentHeight,
            presets: presetContainerPrimarySpans,
            availableSpan: context.workingFrame.height,
            gaps: context.gaps,
            contentInset: contentInset
        )
        let nextIndex = firstDistinctPresetIndex(
            startingAt: candidateIndex,
            forwards: forwards,
            for: column,
            differingFrom: currentHeight,
            context: context
        ) ?? candidateIndex

        let newHeight = NiriSizeChange(presetContainerPrimarySpans[nextIndex]).primarySpanSpec(
            currentPixels: currentHeight,
            axisSpan: context.workingFrame.height,
            gaps: context.gaps
        )
        applyContainerHeight(
            column,
            height: newHeight,
            context: context,
            state: &state
        )
    }

    func toggleFullHeight(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState,
        restore: NiriFullSpanViewportRestore?
    ) {
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: .vertical
        )
        let containers = columns(in: context.workspaceId)
        let activeIndex = state.activeColumnIndex.clamped(to: 0 ... max(0, containers.count - 1))
        func activePosition(in viewport: borrowing ViewportState) -> CGFloat {
            viewport.containerPosition(
                at: activeIndex, containers: containers, gap: context.gaps, sizeKeyPath: \.settledHeight
            )
        }
        let previousActivePosition = activePosition(in: state)
        let contentInset = tabHeightInset(for: column)
        let previousHeight = column.currentHeightForSizing(
            workingAreaHeight: context.workingFrame.height,
            gaps: context.gaps,
            contentInset: contentInset
        )
        cancelInteractiveResize(for: column, in: context.workspaceId)
        let effectiveHeight = column.toggleFullHeightSpec()
        let newHeight = column.resolvedHeightPixels(
            effectiveHeight,
            availableSpan: context.workingFrame.height,
            gaps: context.gaps,
            contentInset: contentInset
        )

        guard abs(newHeight - previousHeight) > 0.001 else { return }
        column.animateHeightTo(
            newHeight: newHeight,
            clock: animationClock,
            config: context.motion.scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: context.workspaceId),
            animated: context.motion.animationsEnabled
        )

        guard isViewportAnchor(column, in: context.workspaceId, state: state) else { return }
        if let restore, restoreFullSpanViewport(restore, for: column, context: context, state: &state) {
            return
        }
        let settings = effectiveSettings(in: context.workspaceId)
        if settings.centerFocusedColumn == .always
            || (settings.alwaysCenterSingleColumn && containers.count == 1)
        {
            ensureContainerSelectionVisible(column, context: context, state: &state)
        } else {
            let currentActivePosition = activePosition(in: state)
            state.rebaseOffset(by: previousActivePosition - currentActivePosition)
        }
        recoverSettledCoverage(context: context, state: &state)
    }
}
