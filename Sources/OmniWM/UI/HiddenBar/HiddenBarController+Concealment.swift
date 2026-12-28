// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension HiddenBarController {
    struct PostActionRefresh {
        let generation: Int
        let bundleID: String
        let shouldConceal: Bool
        let task: Task<Void, Never>
    }

    var configuredHiddenBundleIDs: Set<String> {
        Set(settings.hiddenBar.hiddenBundleIDs)
    }

    var revealedBundleIDs: Set<String> {
        temporarilyRevealed
    }

    var captureEligibleBundleIDs: Set<String> {
        HiddenBarConcealmentPolicy.effectiveHiddenBundleIDs(
            configured: configuredHiddenBundleIDs,
            temporarilyRevealed: temporarilyRevealed
        )
    }

    func applyConcealment(verifiedMenuItemBundleIDs: Set<String> = []) {
        releaseMenuAccessIfNeeded()
        let configured = Set(settings.hiddenBar.hiddenBundleIDs)
        guard HiddenBarConcealmentPolicy.wantsRefresh(
            enabled: settings.effectiveHiddenBarEnabled,
            available: hider.available,
            hiddenBundleIDs: configured
        ) else { return }
        hider.apply(
            configuredBundleIDs: configured,
            hiddenBundleIDs: HiddenBarConcealmentPolicy.effectiveHiddenBundleIDs(
                configured: configured,
                temporarilyRevealed: temporarilyRevealed,
                pendingCapture: capture.bundleIDs
            ),
            verifiedMenuItemBundleIDs: verifiedMenuItemBundleIDs
        )
    }

    func concealRevealed(_ bundleIDs: Set<String>) {
        temporarilyRevealed.subtract(bundleIDs)
        applyConcealment()
    }

    func concealUnlessHeld(_ bundleID: String) {
        concealRevealed(reconcealment.holdsReveal(of: bundleID) ? [] : [bundleID])
    }

    func concealAllRevealed() {
        temporarilyRevealed.removeAll(keepingCapacity: true)
        applyConcealment()
    }

    func handleRunningApplicationChanged(bundleID: String?, terminated: Bool) {
        let configured = Set(settings.hiddenBar.hiddenBundleIDs)
        guard HiddenBarConcealmentPolicy.wantsRefresh(
            enabled: settings.effectiveHiddenBarEnabled,
            available: hider.available,
            hiddenBundleIDs: configured
        ) else { return }

        if terminated, let bundleID {
            temporarilyRevealed.remove(bundleID)
            if menuSession.bundleID == bundleID {
                dismissPanel()
            }
        }

        let snapshot = HiddenBarRunningAppsSnapshot.current()
        temporarilyRevealed.formIntersection(snapshot.bundleIDs)
        invalidatePostActionRefreshIfNeeded(configured: configured, snapshot: snapshot)
        cancelActivationIfInvalid(configured: configured, snapshot: snapshot)
        cancelReconcealIfNoTemporaryReveals()
        let hiddenRunning = configured.intersection(snapshot.bundleIDs)
        iconCache.prune(keeping: hiddenRunning)
        let captures: Set<String>
        if !terminated, let bundleID, configured.contains(bundleID) {
            captures = [bundleID]
        } else if !terminated, bundleID == nil {
            captures = captureNeededBundleIDs(in: hiddenRunning)
        } else {
            captures = []
        }
        capture.reconcile(snapshot: snapshot, captureBundleIDs: captures)
        publishGlyphs()
    }

    func resolveActivationOwner(
        for key: MenuBarItemKey,
        cachedItems: [ResolvedMenuBarItem]?
    ) -> HiddenBarActivationOwner? {
        HiddenBarActivationPolicy.activationOwner(
            bundleID: key.bundleID,
            selectedItem: cachedItems?.first { $0.key == key },
            cachedItems: cachedItems,
            runningCandidates: HiddenBarRunningAppsSnapshot.current().candidates
        )
    }

    func temporarilyReveal(_ bundleID: String, ownerPID: pid_t, withMenuAccess: Bool = false) -> Bool {
        guard settings.effectiveHiddenBarEnabled, hider.available else { return false }
        let hidden = Set(settings.hiddenBar.hiddenBundleIDs)
        let snapshot = HiddenBarRunningAppsSnapshot.current()
        guard hidden.contains(bundleID),
              snapshot.candidates.contains(where: { $0.bundleID == bundleID && $0.pid == ownerPID })
        else { return false }

        guard takeMenuAccessForReveal(required: withMenuAccess) else { return false }
        let wasRevealed = temporarilyRevealed.contains(bundleID)
        temporarilyRevealed.insert(bundleID)
        capture.reconcile(
            snapshot: snapshot,
            captureBundleIDs: []
        )
        guard hider.isRevealed(bundleID) else {
            if !wasRevealed {
                temporarilyRevealed.remove(bundleID)
            }
            applyConcealment()
            return false
        }
        return true
    }

    func schedulePostActionRefresh(for bundleID: String, shouldConceal: Bool) {
        cancelPostActionRefresh()
        postActionRefreshGeneration += 1
        let generation = postActionRefreshGeneration
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await runPostActionRefresh(for: bundleID, generation: generation, shouldConceal: shouldConceal)
        }
        postActionRefresh = PostActionRefresh(
            generation: generation,
            bundleID: bundleID,
            shouldConceal: shouldConceal,
            task: task
        )
    }

    private func runPostActionRefresh(for bundleID: String, generation: Int, shouldConceal: Bool) async {
        await capture.refreshVisibleIcons([bundleID])
        guard !Task.isCancelled, postActionRefresh?.generation == generation else { return }
        guard shouldConceal else {
            postActionRefresh = nil
            return
        }
        let ownerPIDs = HiddenBarRunningAppsSnapshot.menuOwnerPIDs(for: [bundleID])
        let menuOpen = await itemService.isMenuOpen(ownerPIDs: ownerPIDs)
        guard !Task.isCancelled, postActionRefresh?.generation == generation else { return }
        postActionRefresh = nil
        if temporarilyRevealed.contains(bundleID),
           menuSession.bundleID != bundleID,
           activationBundleID != bundleID,
           menuOpen == false
        {
            concealUnlessHeld(bundleID)
        }
        if !temporarilyRevealed.isEmpty,
           menuSession.bundleID == nil,
           activationBundleID == nil
        {
            reconcealment.schedule(intervalSeconds: settings.hiddenBar.resolvedRehideIntervalSeconds)
        }
    }

    @discardableResult
    func cancelPostActionRefresh(preservingRevealFor preservedBundleID: String? = nil) -> Bool {
        guard let refresh = postActionRefresh else { return false }
        postActionRefreshGeneration += 1
        refresh.task.cancel()
        postActionRefresh = nil
        guard refresh.shouldConceal,
              temporarilyRevealed.contains(refresh.bundleID),
              menuSession.bundleID != refresh.bundleID,
              activationBundleID != refresh.bundleID
        else { return false }
        if refresh.bundleID == preservedBundleID {
            return true
        }
        concealUnlessHeld(refresh.bundleID)
        return false
    }

    func abortPendingPostActionReveal(for bundleID: String, pendingConceal: Bool) {
        if pendingConceal {
            concealUnlessHeld(bundleID)
        }
        resumeReconcealIfIdle()
    }

    func invalidatePostActionRefreshIfNeeded(configured: Set<String>, snapshot: HiddenBarRunningAppsSnapshot) {
        guard let refresh = postActionRefresh,
              !configured.contains(refresh.bundleID)
              || !temporarilyRevealed.contains(refresh.bundleID)
              || !snapshot.bundleIDs.contains(refresh.bundleID)
        else { return }
        cancelPostActionRefresh()
        resumeReconcealIfIdle()
    }

    func resumeReconcealIfIdle() {
        guard !temporarilyRevealed.isEmpty,
              reconcealment.task == nil,
              menuSession.bundleID == nil,
              activationBundleID == nil,
              postActionRefresh?.shouldConceal != true
        else { return }
        reconcealment.schedule(intervalSeconds: settings.hiddenBar.resolvedRehideIntervalSeconds)
    }

    func releaseMenuAccessIfNeeded() {
        guard temporarilyRevealed.isEmpty, holdsMenuAccess else { return }
        if setMenuAccess(false) {
            holdsMenuAccess = false
        }
    }

    func refreshAvailabilityAndItems() {
        hider.refreshAvailability()
        refreshItems()
    }

    func refreshItems() {
        performance.recordRefresh()
        let configured = Set(settings.hiddenBar.hiddenBundleIDs)
        guard HiddenBarConcealmentPolicy.wantsRefresh(
            enabled: settings.effectiveHiddenBarEnabled,
            available: hider.available,
            hiddenBundleIDs: configured
        ) else { return }
        let snapshot = HiddenBarRunningAppsSnapshot.current()
        let hiddenRunning = configured.intersection(snapshot.bundleIDs)
        iconCache.prune(keeping: hiddenRunning)
        capture.reconcile(snapshot: snapshot, captureBundleIDs: captureNeededBundleIDs(in: hiddenRunning))
    }

    func captureNeededBundleIDs(
        in runningConfiguredBundleIDs: Set<String>,
        screenCaptureAllowed: Bool = PrivacyAccess.allowsScreenCapture
    ) -> Set<String> {
        Set(runningConfiguredBundleIDs.filter {
            iconCache.needsIconCapture(for: $0, screenCaptureAllowed: screenCaptureAllowed)
        })
    }

    func cancelReconcealIfNoTemporaryReveals() {
        guard temporarilyRevealed.isEmpty else { return }
        reconcealment.cancelIfRunning(reason: .noRevealedItems)
    }

    func startReconcealForTests(revealedBundleIDs: Set<String>) {
        guard !temporarilyRevealed.isEmpty || revealedBundleIDs.isEmpty || takeMenuAccessForReveal() else { return }
        temporarilyRevealed = revealedBundleIDs
        reconcealment.schedule(intervalSeconds: settings.hiddenBar.resolvedRehideIntervalSeconds)
    }

    var temporarilyRevealedBundleIDsForTests: Set<String> {
        temporarilyRevealed
    }
}
