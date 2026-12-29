// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension LayoutRefreshController {
    func pendingRevealTransaction(for windowId: Int) -> PendingRevealTransaction? {
        pendingRevealTransactionsByWindowId[windowId]
    }

    func takePendingRevealTransaction(for windowId: Int, matching transactionId: UInt64?) -> PendingRevealTransaction? {
        guard let pending = pendingRevealTransactionsByWindowId.removeValue(forKey: windowId) else { return nil }
        if let transactionId, pending.id != transactionId {
            pendingRevealTransactionsByWindowId[windowId] = pending
            return nil
        }
        return pending
    }

    func cancelPendingRevealVerification(for windowId: Int) {
        pendingRevealVerificationTasksByWindowId.removeValue(forKey: windowId)?.cancel()
    }

    func hasPendingRevealTransaction(for windowId: Int) -> Bool {
        pendingRevealTransactionsByWindowId[windowId] != nil
    }

    func pendingRevealTransactionId(forWindowId windowId: Int) -> UInt64? {
        pendingRevealTransactionsByWindowId[windowId]?.id
    }

    func currentScratchpadRevealTransactionIds(
        in groupId: UInt64,
        using workspaceManager: WorkspaceManager
    ) -> Set<UInt64> {
        Set(pendingRevealTransactionsByWindowId.values.compactMap { transaction in
            guard transaction.revealGroupId == groupId,
                  pendingRevealTransactionIsCurrent(transaction, using: workspaceManager)
            else {
                return nil
            }
            return transaction.id
        })
    }

    func rebaseScratchpadRevealTransactions(
        _ transactionIds: Set<UInt64>,
        to plannedSeq: UInt64
    ) {
        guard !transactionIds.isEmpty else { return }
        for (windowId, var transaction) in pendingRevealTransactionsByWindowId
            where transactionIds.contains(transaction.id)
        {
            transaction.plannedSeq = plannedSeq
            pendingRevealTransactionsByWindowId[windowId] = transaction
        }
    }

    func shouldUsePendingRevealTransaction(
        for entry: WindowState,
        hiddenState: HiddenState
    ) -> Bool {
        entry.axRef != nil && entry.mode == .floating && hiddenState.isScratchpad
    }

    func beginPendingRevealTransaction(
        for entry: WindowState,
        hiddenState: HiddenState,
        targetFrame: CGRect,
        monitor: Monitor,
        onSuccess: PostLayoutAction? = nil,
        revealGroupId: UInt64? = nil
    ) -> UInt64? {
        guard let controller else { return nil }
        let entry = controller.workspaceManager.entry(for: entry.token) ?? entry
        if var pendingTransaction = pendingRevealTransactionsByWindowId[entry.windowId] {
            if let revealGroupId {
                if let previousGroupId = pendingTransaction.revealGroupId,
                   previousGroupId != revealGroupId
                {
                    revealGroups.detach(pendingTransaction.id, groupId: previousGroupId)
                }
                pendingTransaction.revealGroupId = revealGroupId
                if pendingTransaction.hiddenState.isScratchpad {
                    pendingTransaction.postSuccessActions.removeAll(keepingCapacity: false)
                }
                pendingRevealTransactionsByWindowId[entry.windowId] = pendingTransaction
                revealGroups.register(pendingTransaction.id, groupId: revealGroupId)
                return nil
            }
            if let onSuccess = makePostLayoutAction(
                onSuccess,
                workspaceIds: [entry.workspaceId]
            ) {
                if !pendingTransaction.hiddenState.isScratchpad || pendingTransaction.postSuccessActions.isEmpty {
                    pendingTransaction.postSuccessActions.append(onSuccess)
                    pendingRevealTransactionsByWindowId[entry.windowId] = pendingTransaction
                }
            }
            return nil
        }

        let transactionId = nextPendingRevealTransactionId
        pendingRevealTransactionsByWindowId[entry.windowId] = PendingRevealTransaction(
            id: transactionId,
            token: entry.token,
            pid: entry.pid,
            windowId: entry.windowId,
            workspaceId: entry.workspaceId,
            plannedSeq: controller.workspaceManager.worldSeq,
            targetFrame: targetFrame,
            targetMonitorId: monitor.id,
            hiddenState: hiddenState,
            postSuccessActions: makePostLayoutAction(
                onSuccess,
                workspaceIds: [entry.workspaceId]
            ).map { [$0] } ?? [],
            revealGroupId: revealGroupId
        )
        if let revealGroupId {
            revealGroups.register(transactionId, groupId: revealGroupId)
        }
        nextPendingRevealTransactionId &+= 1
        return transactionId
    }

    func rekeyPendingRevealTransaction(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        entry: WindowState
    ) {
        let oldWindowId = oldToken.windowId
        let newWindowId = newToken.windowId
        guard oldWindowId != newWindowId || oldToken != newToken else { return }
        guard var transaction = pendingRevealTransactionsByWindowId.removeValue(forKey: oldWindowId) else {
            return
        }

        transaction.token = newToken
        transaction.pid = entry.pid
        transaction.windowId = entry.windowId
        transaction.workspaceId = entry.workspaceId
        if let controller {
            transaction.plannedSeq = controller.workspaceManager.worldSeq
        }
        pendingRevealTransactionsByWindowId[newWindowId] = transaction

        if let verificationTask = pendingRevealVerificationTasksByWindowId.removeValue(forKey: oldWindowId) {
            verificationTask.cancel()
            if transaction.delayedVerificationScheduled {
                scheduleDelayedRevealVerification(forWindowId: newWindowId)
            }
        }
    }

    func refreshPendingRevealTransactionPlannedSeq(
        forWindowId windowId: Int,
        transactionId: UInt64
    ) {
        guard let controller,
              var transaction = pendingRevealTransactionsByWindowId[windowId],
              transaction.id == transactionId
        else {
            return
        }
        transaction.plannedSeq = controller.workspaceManager.worldSeq
        pendingRevealTransactionsByWindowId[windowId] = transaction
    }

    func cancelPendingScratchpadReveal(for token: WindowToken) {
        guard let transaction = pendingRevealTransactionsByWindowId[token.windowId],
              transaction.token == token,
              transaction.hiddenState.isScratchpad
        else {
            return
        }
        if let revealGroupId = transaction.revealGroupId {
            discardScratchpadRevealGroupAndReconcile(revealGroupId)
        }
        pendingRevealTransactionsByWindowId.removeValue(forKey: token.windowId)
        pendingRevealVerificationTasksByWindowId.removeValue(forKey: token.windowId)?.cancel()
        controller?.axManager.cancelPendingFrameJobs(
            [(transaction.pid, transaction.windowId)],
            reason: "scratchpad-reveal-cancelled"
        )
    }

    func completePendingRevealTransaction(
        with result: AXFrameApplyResult,
        transactionId: UInt64
    ) {
        guard let transaction = pendingRevealTransactionsByWindowId[result.windowId],
              transaction.id == transactionId
        else {
            return
        }

        let outcome = hiddenRevealTerminalOutcome(for: result, transaction: transaction)

        switch outcome {
        case .success:
            finalizePendingRevealTransactionSuccess(
                forWindowId: result.windowId,
                confirmedFrame: result.confirmedFrame,
                transactionId: transaction.id
            )
        case .delayedVerification:
            guard var pendingTransaction = pendingRevealTransactionsByWindowId[result.windowId],
                  !pendingTransaction.delayedVerificationScheduled
            else {
                return
            }
            pendingTransaction.delayedVerificationScheduled = true
            pendingRevealTransactionsByWindowId[result.windowId] = pendingTransaction
            scheduleDelayedRevealVerification(forWindowId: result.windowId)
        case .failure:
            finalizePendingRevealTransactionFailure(
                forWindowId: result.windowId,
                transactionId: transaction.id
            )
        }
    }

    func pendingRevealTransactionIsCurrent(
        _ transaction: PendingRevealTransaction,
        using workspaceManager: WorkspaceManager
    ) -> Bool {
        if let revealGroupId = transaction.revealGroupId,
           !revealGroups.contains(revealGroupId)
        {
            return false
        }
        return workspaceManager.isSeqCurrent(
            transaction.plannedSeq,
            for: transaction.workspaceId,
            domains: .layoutCommit
        )
    }

    private func scheduleDelayedRevealVerification(forWindowId windowId: Int) {
        pendingRevealVerificationTasksByWindowId[windowId]?.cancel()
        guard let transactionId = pendingRevealTransactionsByWindowId[windowId]?.id else { return }
        pendingRevealVerificationTasksByWindowId[windowId] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.delayedRevealVerificationDelay)
            } catch {
                return
            }
            guard let self else { return }
            let verifiedFrame = self.delayedVerifiedRevealFrame(
                forWindowId: windowId,
                transactionId: transactionId
            )
            if let verifiedFrame {
                self.finalizePendingRevealTransactionSuccess(
                    forWindowId: windowId,
                    confirmedFrame: verifiedFrame,
                    transactionId: transactionId
                )
            } else {
                self.finalizePendingRevealTransactionFailure(
                    forWindowId: windowId,
                    transactionId: transactionId
                )
            }
        }
    }
}
