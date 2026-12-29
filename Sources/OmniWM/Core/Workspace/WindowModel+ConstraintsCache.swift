// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WindowModel {
    struct ConstraintsCacheRecord {
        let constraints: WindowSizeConstraints
        let cachedAt: Date
    }

    func cachedConstraints(
        for token: WindowToken,
        maxAge: TimeInterval = WindowModel.constraintsMaxAge
    ) -> WindowSizeConstraints? {
        guard let record = constraintsCacheByToken[token],
              Date().timeIntervalSince(record.cachedAt) < maxAge
        else {
            return nil
        }
        return record.constraints
    }

    func setCachedConstraints(_ constraints: WindowSizeConstraints, for token: WindowToken, now: Date = Date()) {
        guard entries.index(forKey: token) != nil else { return }
        constraintsCacheByToken[token] = ConstraintsCacheRecord(
            constraints: constraints.normalized(),
            cachedAt: now
        )
    }

    func deferConstraintsRefresh(for token: WindowToken, now: Date = Date()) {
        guard entries.index(forKey: token) != nil else { return }
        let known = constraintsCacheByToken[token]
        let retryAt = now.addingTimeInterval(Self.constraintsRetryDelay)
        constraintsCacheByToken[token] = ConstraintsCacheRecord(
            constraints: known?.constraints ?? .unconstrained,
            cachedAt: max(known?.cachedAt ?? .distantPast, retryAt.addingTimeInterval(-Self.constraintsMaxAge))
        )
    }

    func observedSizeEvidence(for token: WindowToken) -> ObservedSizeEvidence? {
        observedSizeEvidenceByToken[token]
    }

    func setObservedSizeEvidence(_ evidence: ObservedSizeEvidence, for token: WindowToken) -> Bool {
        guard entries.index(forKey: token) != nil else { return false }
        if evidence.isEmpty {
            return observedSizeEvidenceByToken.removeValue(forKey: token) != nil
        }
        guard observedSizeEvidenceByToken[token]?.isWithinFrameTolerance(of: evidence) != true else { return false }
        observedSizeEvidenceByToken[token] = evidence
        return true
    }
}
