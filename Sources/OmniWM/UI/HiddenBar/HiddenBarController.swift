// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class HiddenBarController {
    private struct ActiveActivation: Equatable {
        let bundleID: String
        let pid: pid_t
        let generation: Int
    }

    let statusItems: HiddenBarStatusItems
    let observation = HiddenBarObservation()
    let capture: HiddenBarCaptureSession
    let reconcealment: HiddenBarReconcealment
    let menuSession = HiddenBarMenuSession()
    let settings: SettingsStore
    let hider: NativeMenuBarHider
    let itemService: MenuBarItemService
    let iconCache = HiddenBarIconCache()
    private let forwarder: HiddenBarClickForwarder
    let setMenuAccess: (Bool) -> Bool
    let menuBarHiddenByBar: () -> Bool
    let coversPoint: (CGPoint) -> Bool
    let resolveOverride: ((String, HiddenBarActivationOwner) async -> [ResolvedMenuBarItem]?)?
    var holdsMenuAccess = false
    var menuReadHeldAccess = false

    private var activationTask: Task<Void, Never>?
    var postActionRefresh: PostActionRefresh?
    var postActionRefreshGeneration = 0
    private var activationGeneration = 0
    private var activeActivation: ActiveActivation?
    var activeActivationBundleID: String? {
        activeActivation?.bundleID
    }

    var temporarilyRevealed: Set<String> = [] {
        didSet {
            if !oldValue.isEmpty, temporarilyRevealed.isEmpty, holdsMenuAccess {
                releaseMenuAccessIfNeeded()
            }
        }
    }

    private var didSetup = false
    let performance = HiddenBarPerformanceCapture()

    init(
        settings: SettingsStore,
        hider: NativeMenuBarHider = NativeMenuBarHider(),
        setMenuAccess: @escaping (Bool) -> Bool = { _ in true },
        menuBarHiddenByBar: @escaping () -> Bool = { false },
        coversPoint: @escaping (CGPoint) -> Bool = HiddenBarClickForwarder.isCoveredByOwnWindow,
        resolveItems: ((String, HiddenBarActivationOwner) async -> [ResolvedMenuBarItem]?)? = nil
    ) {
        self.hider = hider
        self.settings = settings
        self.setMenuAccess = setMenuAccess
        self.menuBarHiddenByBar = menuBarHiddenByBar
        self.coversPoint = coversPoint
        resolveOverride = resolveItems
        let itemService = MenuBarItemService()
        self.itemService = itemService
        forwarder = HiddenBarClickForwarder(itemService: itemService)
        statusItems = HiddenBarStatusItems()
        capture = HiddenBarCaptureSession(itemService: itemService, iconCache: iconCache)
        reconcealment = HiddenBarReconcealment(itemService: itemService, performance: performance)
        capture.connect(controller: self)
        reconcealment.connect(controller: self)
        observation.connect(controller: self)
        iconCache.onChange = { [weak self] in
            self?.publishGlyphs()
        }
    }

    func isExemptWindow(_ window: NSWindow) -> Bool {
        statusItems.ownsStatusItemWindow(window) || WorkspaceBarMenuButton.contains(NSApp.currentEvent, in: window)
    }

    var isHidingAvailable: Bool {
        hider.available
    }

    var onCursorWarp: ((CGPoint) -> Void)? {
        get { forwarder.onCursorWarp }
        set { forwarder.onCursorWarp = newValue }
    }

    func systemSettingsAllowance() -> [String: Bool] {
        hider.systemSettingsAllowance()
    }

    func setup() {
        guard !didSetup else { return }
        didSetup = true
        applySettings()
    }

    func applySettings() {
        let normalizedBundleIDs = HiddenBarSettingsPolicy.normalizedBundleIDs(
            settings.hiddenBar.hiddenBundleIDs,
            additionalProtectedBundleIDs: [Bundle.main.bundleIdentifier ?? "com.barut.OmniWM"]
        )
        if settings.hiddenBar.hiddenBundleIDs != normalizedBundleIDs {
            settings.hiddenBar.hiddenBundleIDs = normalizedBundleIDs
        }
        guard settings.effectiveHiddenBarEnabled else {
            deactivate()
            return
        }
        guard didSetup else { return }

        if !itemService.isRunning {
            itemService.start()
        }
        observation.start()
        observation.install()
        hider.refreshAvailability()
        capture.cancel()
        let configured = Set(normalizedBundleIDs)
        if let bundleID = menuSession.bundleID, !configured.contains(bundleID) {
            dismissPanel()
        }
        temporarilyRevealed.formIntersection(configured)

        guard HiddenBarConcealmentPolicy.wantsRefresh(
            enabled: settings.effectiveHiddenBarEnabled,
            available: hider.available,
            hiddenBundleIDs: configured
        ) else {
            clearTemporaryReveals()
            hider.drop()
            dismissPanel()
            iconCache.prune(keeping: [])
            return
        }

        let snapshot = HiddenBarRunningAppsSnapshot.current()
        temporarilyRevealed.formIntersection(snapshot.bundleIDs)
        invalidatePostActionRefreshIfNeeded(configured: configured, snapshot: snapshot)
        cancelActivationIfInvalid(configured: configured, snapshot: snapshot)
        cancelReconcealIfNoTemporaryReveals()
        let hiddenRunning = configured.intersection(snapshot.bundleIDs)
        iconCache.prune(keeping: hiddenRunning)
        capture.reconcile(snapshot: snapshot, captureBundleIDs: captureNeededBundleIDs(in: hiddenRunning))
        publishGlyphs()
    }

    func setEnabled(_ enabled: Bool) {
        settings.hiddenBar.enabled = enabled
        applySettings()
    }

    var shellDrawer: HiddenBarShellDrawer?

    func toggleDrawer(on monitorId: Monitor.ID?, placement: HiddenBarPanelPlacement?) {
        guard let shellDrawer, shellDrawer.isActive() else { return }
        if shellDrawer.isOpen() {
            shellDrawer.close(true)
            return
        }
        guard settings.effectiveHiddenBarEnabled, hider.available, let placement else { return }
        refreshItems()
        shellDrawer.show(currentGlyphs(), monitorId, placement)
    }

    func activate(_ key: MenuBarItemKey) {
        activateHiddenItem(key)
    }

    func openMenu(
        _ key: MenuBarItemKey,
        withMenuAccess: Bool = false,
        onOpen: @escaping (HiddenBarMenuSession.OpenResult) -> Void
    ) {
        let pendingConcealForTarget = cancelPostActionRefresh(preservingRevealFor: key.bundleID)
        menuSession.close()
        if let activeActivation {
            cancelActivationIfCurrent(activeActivation, removeReveal: false)
        }
        forwarder.cancel()
        guard settings.effectiveHiddenBarEnabled, hider.available,
              settings.hiddenBar.hiddenBundleIDs.contains(key.bundleID)
        else {
            abortPendingPostActionReveal(for: key.bundleID, pendingConceal: pendingConcealForTarget)
            Log.hiddenBar.error("Menu acquisition is disabled or unavailable for \(key.bundleID)")
            onOpen(.unavailable)
            return
        }
        let cachedItems = iconCache.resolvedSnapshot(for: key.bundleID)
        guard let owner = resolveActivationOwner(for: key, cachedItems: cachedItems) else {
            abortPendingPostActionReveal(for: key.bundleID, pendingConceal: pendingConcealForTarget)
            Log.hiddenBar.error("No unique current menu item owner for \(key.bundleID)")
            onOpen(.unavailable)
            return
        }
        reconcealment.cancel(reason: .cancelled)
        let wasAlreadyRevealed = !pendingConcealForTarget && temporarilyRevealed.contains(key.bundleID)
        guard temporarilyReveal(key.bundleID, ownerPID: owner.pid, withMenuAccess: withMenuAccess) else {
            Log.hiddenBar.error("Could not reveal menu item for \(key.bundleID), PID \(owner.pid)")
            releaseMenuReveal(key.bundleID, disposition: wasAlreadyRevealed ? .nativeFallback : .conceal)
            onOpen(.unavailable)
            return
        }
        acquireMenuSession(
            key: key,
            owner: owner,
            cachedItems: cachedItems,
            wasAlreadyRevealed: wasAlreadyRevealed,
            onOpen: onOpen
        )
    }

    private func releaseMenuReveal(
        _ bundleID: String,
        disposition: HiddenBarMenuSession.RevealDisposition = .conceal,
        performedAction: Bool = false
    ) {
        if disposition == .conceal {
            if performedAction, temporarilyRevealed.contains(bundleID) {
                schedulePostActionRefresh(for: bundleID, shouldConceal: true)
                return
            }
            concealRevealed([bundleID])
        } else if performedAction, temporarilyRevealed.contains(bundleID) {
            schedulePostActionRefresh(for: bundleID, shouldConceal: false)
        }
        if !temporarilyRevealed.isEmpty {
            reconcealment.schedule(intervalSeconds: settings.hiddenBar.resolvedRehideIntervalSeconds)
        }
    }

    private func currentGlyphs() -> [HiddenBarGlyph] {
        HiddenBarGlyphProjection.current(bundleIDs: settings.hiddenBar.hiddenBundleIDs, iconCache: iconCache)
    }

    func dismissPanel() {
        menuSession.close()
        if shellDrawer?.isOpen() == true {
            shellDrawer?.close(false)
        }
    }

    func publishGlyphs() {
        shellDrawer?.refresh(currentGlyphs())
    }

    func cleanup() {
        didSetup = false
        deactivate()
    }

    private func deactivate() {
        observation.invalidate()
        capture.cancel()
        forwarder.cancel()
        clearTemporaryReveals()
        dismissPanel()
        observation.removeObservers()
        hider.drop()
        if itemService.isRunning {
            itemService.stop()
        }
        iconCache.prune(keeping: [])
    }

    var isItemServiceRunningForTests: Bool {
        itemService.isRunning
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
}

extension HiddenBarController {
    private func acquireMenuSession(
        key: MenuBarItemKey,
        owner: HiddenBarActivationOwner,
        cachedItems: [ResolvedMenuBarItem]?,
        wasAlreadyRevealed: Bool,
        onOpen: @escaping (HiddenBarMenuSession.OpenResult) -> Void
    ) {
        menuSession.acquire(
            target: .init(key: key, ownerPID: owner.pid, cachedItems: cachedItems),
            resolve: { [weak self] in
                let items = await self?.resolveRevealedItems(for: key.bundleID, owner: owner)
                self?.menuReadHeldAccess = self?.holdsMenuAccess ?? false
                return items
            },
            onResolve: { [weak self] items in
                if cachedItems == nil {
                    self?.iconCache.replaceResolvedItems([key.bundleID: items])
                }
            },
            release: { [weak self] disposition in
                self?.releaseMenuReveal(
                    key.bundleID,
                    disposition: wasAlreadyRevealed ? .nativeFallback : disposition,
                    performedAction: self?.menuSession.lastClosePerformedAction == true
                )
            },
            onOpen: retryingWithMenuAccess(key, onOpen: onOpen)
        )
    }

    private func activateHiddenItem(_ key: MenuBarItemKey) {
        let pendingConcealForTarget = cancelPostActionRefresh(preservingRevealFor: key.bundleID)
        guard settings.effectiveHiddenBarEnabled, hider.available,
              Set(settings.hiddenBar.hiddenBundleIDs).contains(key.bundleID)
        else {
            abortPendingPostActionReveal(for: key.bundleID, pendingConceal: pendingConcealForTarget)
            return
        }
        let cachedItems = iconCache.resolvedSnapshot(for: key.bundleID)
        let cachedIcons = iconCache.icons.filter { $0.key.bundleID == key.bundleID }
        guard let owner = resolveActivationOwner(for: key, cachedItems: cachedItems) else {
            abortPendingPostActionReveal(for: key.bundleID, pendingConceal: pendingConcealForTarget)
            return
        }
        reconcealment.cancel(reason: .cancelled)
        guard temporarilyReveal(key.bundleID, ownerPID: owner.pid) else {
            handleFailedActivationReveal(for: key.bundleID, pendingConceal: pendingConcealForTarget)
            return
        }
        activationTask?.cancel()
        activationGeneration += 1
        let activation = ActiveActivation(bundleID: key.bundleID, pid: owner.pid, generation: activationGeneration)
        activeActivation = activation
        activationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await resolveAndActivate(
                activation,
                key: key,
                owner: owner,
                cachedItems: cachedItems,
                cachedIcons: cachedIcons
            )
        }
    }

    private func handleFailedActivationReveal(for bundleID: String, pendingConceal: Bool) {
        if pendingConceal {
            concealRevealed([bundleID])
        }
        cancelActivationIfInvalid(
            configured: Set(settings.hiddenBar.hiddenBundleIDs),
            snapshot: HiddenBarRunningAppsSnapshot.current()
        )
        if HiddenBarActivationPolicy.shouldResumeReconcealAfterFailedReveal(
            hasTemporaryReveals: !temporarilyRevealed.isEmpty,
            activationInFlight: activationTask != nil
        ) {
            reconcealment.schedule(intervalSeconds: settings.hiddenBar.resolvedRehideIntervalSeconds)
        }
    }

    private func resolveAndActivate(
        _ activation: ActiveActivation,
        key: MenuBarItemKey,
        owner: HiddenBarActivationOwner,
        cachedItems: [ResolvedMenuBarItem]?,
        cachedIcons: [MenuBarItemKey: CapturedIcon]
    ) async {
        guard let freshItems = await resolveRevealedItems(
            for: key.bundleID,
            owner: owner,
            clicking: key
        ) else {
            finishActivation(activation)
            return
        }
        guard activationIsValid(activation) else {
            cancelActivationIfCurrent(activation, removeReveal: true)
            return
        }
        let capturedFreshIcons = await HiddenBarIconCaptureService.captureVisible(
            freshItems,
            timeout: HiddenBarIconCaptureService.captureDeadline
        )
        let freshIcons = capturedFreshIcons ?? [:]
        guard activationIsValid(activation) else {
            cancelActivationIfCurrent(activation, removeReveal: true)
            return
        }
        let target = HiddenBarActivationPolicy.activationTarget(
            for: key,
            cachedItems: cachedItems,
            cachedIcons: cachedIcons,
            freshItems: freshItems,
            freshIcons: freshIcons
        )
        guard activationIsValid(activation) else {
            cancelActivationIfCurrent(activation, removeReveal: true)
            return
        }
        iconCache.replaceResolvedItems(
            [key.bundleID: freshItems],
            capturedIcons: freshIcons,
            replacingCapturedIcons: capturedFreshIcons != nil
        )
        guard activationIsValid(activation) else {
            cancelActivationIfCurrent(activation, removeReveal: true)
            return
        }
        if let target {
            await forwarder.forward(to: target)
        }
        finishActivation(activation)
    }

    private func finishActivation(_ activation: ActiveActivation) {
        guard activationIsValid(activation) else {
            cancelActivationIfCurrent(activation, removeReveal: true)
            return
        }
        activeActivation = nil
        activationTask = nil
        if temporarilyRevealed.contains(activation.bundleID) {
            reconcealment.schedule(intervalSeconds: settings.hiddenBar.resolvedRehideIntervalSeconds)
        }
    }

    private func activationIsValid(_ activation: ActiveActivation) -> Bool {
        guard !Task.isCancelled,
              activation.generation == activationGeneration,
              activeActivation == activation
        else { return false }
        return HiddenBarActivationPolicy.activationContextIsValid(
            bundleID: activation.bundleID,
            pid: activation.pid,
            configuredBundleIDs: Set(settings.hiddenBar.hiddenBundleIDs),
            temporarilyRevealedBundleIDs: temporarilyRevealed,
            runningCandidates: HiddenBarRunningAppsSnapshot.current().candidates
        )
    }

    func cancelActivationIfInvalid(configured: Set<String>, snapshot: HiddenBarRunningAppsSnapshot) {
        guard let activation = activeActivation,
              !HiddenBarActivationPolicy.activationContextIsValid(
                  bundleID: activation.bundleID,
                  pid: activation.pid,
                  configuredBundleIDs: configured,
                  temporarilyRevealedBundleIDs: temporarilyRevealed,
                  runningCandidates: snapshot.candidates
              )
        else { return }
        cancelActivationIfCurrent(activation, removeReveal: true)
    }

    private func cancelActivationIfCurrent(_ activation: ActiveActivation, removeReveal: Bool) {
        guard activeActivation == activation else { return }
        if removeReveal {
            temporarilyRevealed.remove(activation.bundleID)
        }
        activationGeneration += 1
        activationTask?.cancel()
        activationTask = nil
        activeActivation = nil
        if !temporarilyRevealed.isEmpty {
            reconcealment.schedule(intervalSeconds: settings.hiddenBar.resolvedRehideIntervalSeconds)
        }
    }

    func clearTemporaryReveals() {
        reconcealment.cancel(reason: .cancelled)
        postActionRefreshGeneration += 1
        postActionRefresh?.task.cancel()
        postActionRefresh = nil
        activationGeneration += 1
        activationTask?.cancel()
        activationTask = nil
        activeActivation = nil
        temporarilyRevealed.removeAll()
        releaseMenuAccessIfNeeded()
    }
}
