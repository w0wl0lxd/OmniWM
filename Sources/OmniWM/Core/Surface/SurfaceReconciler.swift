// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

@MainActor
final class SurfaceReconciler {
    typealias TabRailApply = @MainActor (WMController, [TabRailInfo], Bool) -> Void
    typealias NativeFullscreenPlaceholderApply = @MainActor (
        WMController,
        [NativeFullscreenPlaceholderUpdate],
        Bool
    ) -> Void

    weak var controller: WMController?
    var reconcileScheduled = false
    var forceOrderingOnNextReconcile = false
    var pendingReconcileScope: ReconcileScope?
    private(set) var passCounters = ReconcilePassCounters()
    var overlayOrderCheckTask: Task<Void, Never>?
    var pendingOverlaySelection: WindowToken?
    var pendingStatusBarBadgeRefresh = false
    var pendingWorkspaceBorderFadeToken: WindowToken?
    var pendingWorkspaceBorderFadeWorkspaceId: WorkspaceDescriptor.ID?
    var settledBorderBounds: SettledBorderBounds?
    var frameRegistrationsAvailableForTesting: Bool?
    let borderApplier: BorderSurfaceApplier
    let parkingEdgeMaskManager = ParkingEdgeMaskManager()
    let statusBarSettings: StatusBarSettings
    private let applyTabRails: TabRailApply
    private let applyNativeFullscreenPlaceholders: NativeFullscreenPlaceholderApply
    let overlaysBelow: @MainActor (CGWindowID, CGWindowID?, CGWindowID?) -> (ring: Bool, rail: Bool)?
    let nativeFullscreenState = NativeFullscreenSurfaceState()
    var appliedScene = DesiredSurfaceScene.empty
    var inactiveDimmer: InactiveWindowDimmer
    var appliedWindowFlags: [WindowToken: DesiredWindowFlags]?

    func nativeFullscreenDiagnosticsSnapshot() -> FullscreenSurfaceDiagnosticsSnapshot {
        nativeFullscreenState.diagnostics(applied: appliedScene.placeholders, controller: controller)
    }

    init(
        controller: WMController,
        borderApplier: BorderSurfaceApplier = BorderSurfaceApplier(),
        applyTabRails: @escaping TabRailApply = { controller, infos, forceOrdering in
            controller.tabRailManager.updateRails(
                infos, forceOrdering: forceOrdering, style: controller.tabRailStyle
            )
        },
        applyNativeFullscreenPlaceholders: @escaping NativeFullscreenPlaceholderApply = {
            controller,
            placeholders,
            forceOrdering in
            controller.nativeFullscreenPlaceholderManager.apply(
                placeholders,
                forceOrdering: forceOrdering
            )
        },
        overlaysBelow: @escaping @MainActor (CGWindowID, CGWindowID?, CGWindowID?) -> (ring: Bool, rail: Bool)? =
            SurfaceReconciler.liveOverlaysBelow,
        inactiveDimmingSystem: InactiveDimmingSystem = .live
    ) {
        self.controller = controller
        self.borderApplier = borderApplier
        statusBarSettings = controller.settings.statusBar
        self.applyTabRails = applyTabRails
        self.applyNativeFullscreenPlaceholders = applyNativeFullscreenPlaceholders
        self.overlaysBelow = overlaysBelow
        inactiveDimmer = InactiveWindowDimmer(system: inactiveDimmingSystem)
        borderApplier.onWindowLevelResolved = { [weak self] in
            self?.noteBorderChanged()
        }
        borderApplier.onDisplayScaleInvalidated = { [weak self] in
            guard let self else { return }
            invalidateBorderBounds()
            noteBorderChanged()
        }
        borderApplier.onCornerSampleResolved = { [weak self] in
            self?.noteBorderChanged()
        }
        configureParkingEdgeCallbacks(parkingEdgeMaskManager)
    }

    func noteBorderChanged() {
        scheduleReconcile(.borderOnly)
    }

    func scheduleReconcile(_ scope: ReconcileScope) {
        let pending = pendingReconcileScope ?? scope
        pendingReconcileScope = pending.coalesced(with: scope)
        guard !reconcileScheduled else { return }
        reconcileScheduled = true
        let mainRunLoop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(mainRunLoop, CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated {
                self.flushScheduledReconcile()
            }
        }
        CFRunLoopWakeUp(mainRunLoop)
    }

    func noteRestackOccurred() {
        forceOrderingOnNextReconcile = true
        noteBorderChanged()
    }

    func reconcileWorkspacePresentationNow() {
        if pendingReconcileScope == .barsOnly { pendingReconcileScope = .fullScene }
        reconcileNow()
    }

    func reconcileNow() {
        let scope = pendingReconcileScope ?? .fullScene
        let forceOrdering = forceOrderingOnNextReconcile
        let refreshStatusBarBadges = pendingStatusBarBadgeRefresh
        reconcileScheduled = false
        forceOrderingOnNextReconcile = false
        pendingReconcileScope = nil
        pendingStatusBarBadgeRefresh = false
        passCounters.record(scope)
        switch scope {
        case .barsOnly:
            runBarsReconcile()
        case .borderOnly:
            runBorderReconcile(forceOrdering: forceOrdering)
            if refreshStatusBarBadges, let controller, controller.statusBarShowsWorkspaceBadges {
                controller.refreshStatusBar()
            }
        case .bordersAndBars:
            runBorderReconcile(forceOrdering: forceOrdering)
            runBarsAndIslandsReconcile(refreshStatusBarBadges: refreshStatusBarBadges)
        case .fullScene:
            runFullReconcile(forceOrdering: forceOrdering)
        }
        if inactiveDimmer.isDirty { reconcileInactiveDimming() }
    }

    func reconcileAnimationTick() {
        guard let controller, controller.settings.borders.enabled else { return }
        let world = WorldView(controller: controller)
        let desiredBorder = world.hasStartedServices
            ? SurfaceDerivation.deriveAnimationBorder(world: world, previous: appliedScene.border)
            : nil
        let outcome = borderApplier.apply(
            desiredBorder,
            forceOrdering: false,
            refreshCornerRadii: false
        )
        appliedScene.border = outcome.didApply ? desiredBorder : nil
        if outcome.needsWindowLevelRetry {
            noteBorderChanged()
        }
    }

    func applyAcceptedNativeFullscreenSlots(
        _ slots: [WindowToken: NativeFullscreenSlotProjection],
        workspaceId: WorkspaceDescriptor.ID,
        displayId: CGDirectDisplayID,
        displayContext: NativeFullscreenDisplayContext
    ) {
        guard let controller else { return }
        let update = NativeFullscreenSurfaceProjectionUpdate(
            slots: slots,
            workspaceId: workspaceId,
            displayId: displayId,
            displayContext: displayContext
        )
        guard nativeFullscreenState.accept(update, controller: controller) else { return }

        var needsManagerApply = false
        for index in appliedScene.placeholders.indices {
            let previous = appliedScene.placeholders[index]
            guard previous.workspaceId == workspaceId,
                  let descriptor = nativeFullscreenState.descriptor(for: previous.originalToken)
            else { continue }

            let resolution = nativeFullscreenState.resolvedNativeFullscreenPlaceholder(
                descriptor,
                previous: previous,
                controller: controller
            )
            let next = resolution.update
            guard next != previous else { continue }

            appliedScene.placeholders[index] = next
            NativeFullscreenSurfaceTrace.traceSurfaceAppliedIfSignificant(
                next,
                previous: previous,
                reason: resolution.reason
            )
            if previous.originalToken == next.originalToken,
               previous.currentToken == next.currentToken,
               previous.workspaceId == next.workspaceId,
               previous.selected == next.selected,
               previous.visible == next.visible
            {
                controller.nativeFullscreenPlaceholderManager.moveForAnimation(next)
            } else {
                needsManagerApply = true
            }
        }

        if needsManagerApply {
            controller.nativeFullscreenPlaceholderManager.apply(appliedScene.placeholders)
        }
    }

    func applyAcceptedTabRailGeometry(
        _ commands: [TabRailGeometryCommand],
        workspaceId: WorkspaceDescriptor.ID,
        displayId: CGDirectDisplayID
    ) {
        guard !commands.isEmpty,
              let controller,
              controller.hasStartedServices,
              let monitor = controller.workspaceManager.monitor(for: workspaceId),
              monitor.displayId == displayId,
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == workspaceId
        else {
            return
        }
        appliedScene.applyTabRailGeometry(commands, in: workspaceId)
        controller.tabRailManager.applyAnimationGeometry(commands, in: workspaceId)
    }

    private func flushScheduledReconcile() {
        guard reconcileScheduled else { return }
        reconcileNow()
    }
}

extension SurfaceReconciler {
    private func runFullReconcile(forceOrdering: Bool) {
        BorderOpMetricsRecorder.shared.noteFullScenePass()
        guard let controller else { return }
        let world = makeBorderWorldView(controller)
        nativeFullscreenState.prepareForReconcile(
            servicesStarted: world.hasStartedServices,
            workspaceManager: controller.workspaceManager
        )
        var desired = SurfaceDerivation.derive(world: world, retainedBounds: &settledBorderBounds)
        nativeFullscreenState.replaceDescriptors(desired.placeholders)
        desired.placeholders = desired.placeholders.map { descriptor in
            let previous = appliedScene.placeholders.first {
                $0.originalToken == descriptor.originalToken
            }
            let resolution = nativeFullscreenState.resolvedNativeFullscreenPlaceholder(
                descriptor,
                previous: previous,
                controller: controller
            )
            let resolved = resolution.update
            if resolved != previous {
                NativeFullscreenSurfaceTrace.traceSurfaceAppliedIfSignificant(
                    resolved,
                    previous: previous,
                    reason: resolution.reason
                )
            }
            return resolved
        }
        let outcome = applyFull(
            desired,
            on: controller,
            forceOrdering: forceOrdering,
            refreshCornerRadii: shouldRefreshCornerRadii(for: desired.border, controller: controller)
        )
        if outcome.needsWindowLevelRetry {
            noteBorderChanged()
        }
    }

    func runBorderReconcile(forceOrdering: Bool, beforePreviewUncover: Bool = false) {
        BorderOpMetricsRecorder.shared.noteBorderOnlyPass()
        guard let controller else { return }
        let world = makeBorderWorldView(controller)
        let desiredBorder = world.hasStartedServices
            ? SurfaceDerivation.deriveBorder(world: world, retainedBounds: &settledBorderBounds)
            : nil
        let outcome = applyBorderAndRestackPictures(
            desiredBorder, forceOrdering: forceOrdering,
            refreshCornerRadii: shouldRefreshCornerRadii(for: desiredBorder, controller: controller),
            beforePreviewUncover: beforePreviewUncover
        )
        if forceOrdering {
            applyTabRails(controller, appliedScene.tabRails, true)
            applyNativeFullscreenPlaceholders(controller, appliedScene.placeholders, true)
        }
        appliedScene.border = outcome.didApply ? desiredBorder : nil
        if outcome.needsWindowLevelRetry {
            noteBorderChanged()
        }
    }

    private func applyFull(
        _ desired: DesiredSurfaceScene,
        on controller: WMController,
        forceOrdering: Bool,
        refreshCornerRadii: Bool
    ) -> BorderSurfaceApplyResult {
        controller.workspaceBarManager.apply(desired.bars)
        controller.workspaceBarManager.applyIslands(desired.islands)
        if controller.scriptLayoutObserver != nil {
            ConfigScriptEventObservers.publishLayoutChange(
                from: appliedScene.niriColumns, to: desired.niriColumns, controller: controller
            )
        }
        if appliedWindowFlags != nil || (!desired.niriColumnsAreFlexOnly && !desired.niriColumns.isEmpty) {
            publishFullSceneWorkspaceDataChanges(to: desired, on: controller)
        } else {
            controller.publishWorkspaceDataChanges(from: appliedScene, to: desired)
        }
        let borderOutcome = applyBorderAndRestackPictures(
            desired.border,
            forceOrdering: forceOrdering,
            refreshCornerRadii: refreshCornerRadii
        )
        if desired.tabRails != appliedScene.tabRails || desired.tabRailStyle != appliedScene
            .tabRailStyle || forceOrdering
        {
            applyTabRails(controller, desired.tabRails, forceOrdering)
        }
        if desired.placeholders != appliedScene.placeholders || forceOrdering {
            applyNativeFullscreenPlaceholders(controller, desired.placeholders, forceOrdering)
        }
        if desired.parkingEdgeMasks != appliedScene.parkingEdgeMasks {
            parkingEdgeMaskManager.apply(desired.parkingEdgeMasks)
        }
        appliedScene = desired
        controller.publishPointerEdgeTopology()
        if !borderOutcome.didApply {
            appliedScene.border = nil
        }
        return borderOutcome
    }
}

extension SurfaceReconciler {
    fileprivate func shouldRefreshCornerRadii(
        for border: DesiredBorderSurface?,
        controller: WMController
    ) -> Bool {
        guard let border, !border.isMoving,
              let workspaceId = controller.workspaceManager.workspace(for: border.token)
        else {
            return false
        }
        return !controller.workspaceManager.animationDriver.hasMotion(in: workspaceId)
            && (!controller.hasActiveDwindleAnimations
                || !controller.layoutRefreshController.hasDwindleAnimationRunning(in: workspaceId))
            && !controller.axManager.hasPendingFrameWrite(for: border.windowId)
    }

    func updateAppliedBarsAndIslands(bars: [DesiredBarSurface], islands: [DesiredIslandSurface]) {
        appliedScene.bars = bars
        appliedScene.islands = islands
    }

    fileprivate func runBarsReconcile() {
        guard let controller else { return }
        let world = WorldView(controller: controller)
        let bars = world.hasStartedServices ? world.barSurfaces() : []
        controller.workspaceBarManager.apply(bars)
        controller.publishWorkspaceBarDataChanges(from: appliedScene.bars, to: bars)
        appliedScene.bars = bars
    }
}
