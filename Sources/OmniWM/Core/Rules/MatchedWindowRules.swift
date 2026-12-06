// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
struct ComposedUserRules {
    private(set) var primary: CompiledWindowRule?
    private(set) var layout: CompiledWindowRule?
    private(set) var destination: CompiledWindowRule?
    private(set) var minWidth: CompiledWindowRule?
    private(set) var minHeight: CompiledWindowRule?
    private(set) var maxWidth: CompiledWindowRule?
    private(set) var maxHeight: CompiledWindowRule?
    private(set) var monitor: CompiledWindowRule?
    private(set) var initialState: CompiledWindowRule?
    private(set) var border: CompiledWindowRule?
    private(set) var initialContainerPrimarySpan: CompiledWindowRule?

    var isEmpty: Bool {
        primary == nil
    }

    mutating func add(_ candidate: CompiledWindowRule) {
        let rule = candidate.rule
        Self.keepHigherRanked(&primary, candidate)
        if rule.effectiveLayoutAction != .auto {
            Self.keepHigherRanked(&layout, candidate)
        }
        if rule.assignedWorkspaceName != nil || rule.validScratchpad != nil {
            Self.keepHigherRanked(&destination, candidate)
        }
        if rule.minWidth != nil {
            Self.keepHigherRanked(&minWidth, candidate)
        }
        if rule.minHeight != nil {
            Self.keepHigherRanked(&minHeight, candidate)
        }
        if rule.validMaxWidth != nil {
            Self.keepHigherRanked(&maxWidth, candidate)
        }
        if rule.validMaxHeight != nil {
            Self.keepHigherRanked(&maxHeight, candidate)
        }
        if rule.assignedMonitorName != nil {
            Self.keepHigherRanked(&monitor, candidate)
        }
        if rule.requestsMaximizedColumn {
            Self.keepHigherRanked(&initialState, candidate)
        }
        if rule.hidesBorder {
            Self.keepHigherRanked(&border, candidate)
        }
        if rule.validInitialContainerPrimarySpan != nil {
            Self.keepHigherRanked(&initialContainerPrimarySpan, candidate)
        }
    }

    private static func keepHigherRanked(_ winner: inout CompiledWindowRule?, _ candidate: CompiledWindowRule) {
        if let current = winner, !candidate.outranks(current) { return }
        winner = candidate
    }
}

@MainActor
struct MatchedWindowRules {
    let userRules: ComposedUserRules
    let builtInRule: CompiledWindowRule?

    func explicitDecision(for facts: WindowRuleFacts) -> WindowDecision? {
        if let layoutRule = userRules.layout, let decision = explicitDecision(layoutRule) {
            return decision
        }
        if let builtInRule,
           builtInRule.canApplyExplicitly(to: facts),
           let decision = explicitDecision(builtInRule)
        {
            return decision
        }
        return nil
    }

    func fallbackDecision(
        disposition: WindowDecisionDisposition,
        source: WindowDecisionSource? = nil,
        deferredReason: WindowDecisionDeferredReason? = nil
    ) -> WindowDecision {
        makeDecision(
            disposition: disposition,
            source: source ?? fallbackSource(),
            layoutDecisionKind: .fallbackLayout,
            deferredReason: deferredReason
        )
    }

    func heuristicDecision(for facts: WindowRuleFacts, tilesStandardWindows: Bool = false) -> WindowDecision {
        let heuristic = AXWindowService.heuristicDisposition(for: facts.ax, tilesStandardWindows: tilesStandardWindows)
        return makeDecision(
            disposition: heuristic.disposition,
            source: userRules.primary.map { .userRule($0.rule.id) } ?? .heuristic,
            layoutDecisionKind: .fallbackLayout,
            heuristicReasons: heuristic.reasons,
            deferredReason: heuristic.disposition == .undecided ? .attributeFetchFailed : nil
        )
    }

    private func explicitDecision(_ compiled: CompiledWindowRule) -> WindowDecision? {
        let source: WindowDecisionSource
        let layoutRuleId: UUID?
        switch compiled.source {
        case .user:
            source = .userRule(compiled.rule.id)
            layoutRuleId = compiled.rule.id
        case let .builtIn(name):
            source = .builtInRule(name)
            layoutRuleId = nil
        }
        let disposition: WindowDecisionDisposition
        switch compiled.rule.effectiveLayoutAction {
        case .float:
            disposition = .floating
        case .tile:
            disposition = .managed
        case .auto:
            return nil
        }
        return makeDecision(
            disposition: disposition,
            source: source,
            layoutDecisionKind: .explicitLayout,
            layoutRuleId: layoutRuleId
        )
    }

    private func fallbackSource() -> WindowDecisionSource {
        if let primary = userRules.primary {
            return .userRule(primary.rule.id)
        }
        if let builtInRule, case let .builtIn(name) = builtInRule.source {
            return .builtInRule(name)
        }
        return .heuristic
    }

    private func makeDecision(
        disposition: WindowDecisionDisposition,
        source: WindowDecisionSource,
        layoutDecisionKind: WindowDecisionLayoutKind,
        layoutRuleId: UUID? = nil,
        heuristicReasons: [AXWindowHeuristicReason] = [],
        deferredReason: WindowDecisionDeferredReason? = nil
    ) -> WindowDecision {
        let destinationRule = userRules.destination?.rule
        let scratchpad = destinationRule?.validScratchpad
        let workspaceName = scratchpad == nil ? destinationRule?.assignedWorkspaceName : nil
        return WindowDecision(
            disposition: disposition,
            source: source,
            layoutDecisionKind: layoutDecisionKind,
            workspaceName: workspaceName,
            assignToWorkspaceForAllWindows: workspaceName != nil && destinationRule?
                .assignToWorkspaceForAllWindows == true,
            assignToMonitor: scratchpad == nil ? userRules.monitor?.rule.assignedMonitorName : nil,
            ruleEffects: ManagedWindowRuleEffects(
                minWidth: userRules.minWidth?.rule.minWidth,
                minHeight: userRules.minHeight?.rule.minHeight,
                maxWidth: userRules.maxWidth?.rule.validMaxWidth,
                maxHeight: userRules.maxHeight?.rule.validMaxHeight,
                hidesBorder: userRules.border != nil
            ),
            admissionHints: ManagedWindowAdmissionHints(
                initialNiriContainerPrimarySpan: userRules.initialContainerPrimarySpan?.rule
                    .validInitialContainerPrimarySpan,
                initialNiriColumnMaximized: userRules.initialState != nil,
                scratchpad: scratchpad
            ),
            ruleProvenance: WindowRuleProvenance(
                layout: layoutRuleId,
                workspace: scratchpad == nil ? destinationRule?.id : nil,
                minWidth: userRules.minWidth?.rule.id,
                minHeight: userRules.minHeight?.rule.id,
                maxWidth: userRules.maxWidth?.rule.id,
                maxHeight: userRules.maxHeight?.rule.id,
                monitor: scratchpad == nil ? userRules.monitor?.rule.id : nil,
                initialState: userRules.initialState?.rule.id,
                border: userRules.border?.rule.id,
                initialContainerPrimarySpan: userRules.initialContainerPrimarySpan?.rule.id,
                scratchpad: scratchpad == nil ? nil : destinationRule?.id
            ),
            heuristicReasons: heuristicReasons,
            deferredReason: deferredReason
        )
    }
}
