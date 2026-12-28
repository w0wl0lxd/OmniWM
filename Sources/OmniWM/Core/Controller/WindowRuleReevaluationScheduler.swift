// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
final class WindowRuleReevaluationScheduler {
    typealias Reevaluation = (
        _ controller: WMController, _ targets: Set<WindowRuleReevaluationTarget>, _ motion: WindowRuleMotionYield
    ) async -> WindowRuleReevaluationOutcome

    private weak var controller: WMController?
    private var pendingWindowRuleReevaluationTask: Task<Void, Never>?
    private(set) var pendingWindowRuleReevaluationTargets: Set<WindowRuleReevaluationTarget> = []
    private var pendingWindowRuleReevaluationGeneration: UInt64 = 0
    private var motionDeadline: ContinuousClock.Instant?
    private let reevaluate: Reevaluation
    static let maximumMotionDelay: Duration = .seconds(1)
    var clock: () -> ContinuousClock.Instant = { ContinuousClock.now }
    var readWindowFacts: @Sendable (
        AXWindowRef, NSApplication.ActivationPolicy?, String?, Bool
    ) -> AXWindowService.CollectedFacts = AXWindowService.collectWindowFacts
    var pidInventoryForTests: ((pid_t) async -> [AXWindowRef])?
    var axWindowRefProvider: (WindowToken) -> AXWindowRef? = { token in
        AXWindowService.axWindowRef(for: UInt32(token.windowId), pid: token.pid)
    }

    init(
        controller: WMController,
        reevaluate: @escaping Reevaluation = {
            await $0.reevaluateWindowRules(for: $1, yieldingTo: $2)
        }
    ) {
        self.controller = controller
        self.reevaluate = reevaluate
    }

    func reset() {
        pendingWindowRuleReevaluationTask?.cancel()
        pendingWindowRuleReevaluationTask = nil
        pendingWindowRuleReevaluationTargets.removeAll()
        pendingWindowRuleReevaluationGeneration &+= 1
        motionDeadline = nil
    }

    func schedule(
        targets: Set<WindowRuleReevaluationTarget>
    ) {
        guard let controller,
              controller.windowRuleEngine.needsWindowReevaluation
        else {
            reset()
            return
        }
        guard !targets.isEmpty else {
            return
        }

        pendingWindowRuleReevaluationTargets.formUnion(targets)
        pendingWindowRuleReevaluationTask?.cancel()
        pendingWindowRuleReevaluationGeneration &+= 1
        let generation = pendingWindowRuleReevaluationGeneration
        pendingWindowRuleReevaluationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(25))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.pendingWindowRuleReevaluationGeneration == generation,
                  let controller = self.controller
            else { return }
            let motion = self.motionToYieldTo(in: controller.layoutRefreshController)
            guard !motion.isHeld(by: controller.layoutRefreshController) else {
                self.pendingWindowRuleReevaluationTask = nil
                self.schedule(targets: self.pendingWindowRuleReevaluationTargets)
                return
            }
            let targets = self.pendingWindowRuleReevaluationTargets
            let outcome = await self.reevaluate(controller, targets, motion)
            guard !Task.isCancelled, self.pendingWindowRuleReevaluationGeneration == generation else { return }
            self.pendingWindowRuleReevaluationTask = nil
            if outcome.stale {
                self.schedule(targets: targets)
            } else {
                self.motionDeadline = nil
                self.pendingWindowRuleReevaluationTargets.removeAll()
            }
        }
    }

    // A run reads AX on the main actor and stalls any animation, on any display. It waits for
    // a column scroll without a limit. The deadline keeps back-to-back workspace slides and
    // Dwindle animations from postponing the rules forever.
    private func motionToYieldTo(in refresh: LayoutRefreshController) -> WindowRuleMotionYield {
        guard refresh.hasAnimationInMotion else {
            motionDeadline = nil
            return .anyAnimation
        }
        guard !WindowRuleMotionYield.columnScrolls.isHeld(by: refresh) else { return .columnScrolls }
        let now = clock()
        let deadline = motionDeadline ?? now + Self.maximumMotionDelay
        motionDeadline = deadline
        return now < deadline ? .anyAnimation : .columnScrolls
    }
}
