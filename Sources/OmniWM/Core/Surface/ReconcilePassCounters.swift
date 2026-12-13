// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

// Always-on, unlike BorderOpMetricsRecorder, which counts only during a trace capture.
struct ReconcilePassCounters: Equatable, Sendable {
    private(set) var barsOnly: UInt64 = 0
    private(set) var borderOnly: UInt64 = 0
    private(set) var bordersAndBars: UInt64 = 0
    private(set) var fullScene: UInt64 = 0

    var total: UInt64 {
        barsOnly &+ borderOnly &+ bordersAndBars &+ fullScene
    }

    mutating func record(_ scope: SurfaceReconciler.ReconcileScope) {
        switch scope {
        case .barsOnly:
            barsOnly &+= 1
        case .borderOnly:
            borderOnly &+= 1
        case .bordersAndBars:
            bordersAndBars &+= 1
        case .fullScene:
            fullScene &+= 1
        }
    }

    mutating func reset() {
        self = ReconcilePassCounters()
    }

    func formatted() -> String {
        "barsOnly=\(barsOnly) borderOnly=\(borderOnly) "
            + "bordersAndBars=\(bordersAndBars) fullScene=\(fullScene) total=\(total)"
    }
}

extension SurfaceReconciler {
    // A title change reaches the bars and the island window list, which the narrow pass redraws, but
    // also the tab rail hover cards and the native fullscreen placeholders. Only the full scene
    // redraws those, and event subscribers read the same scene, so the narrow scope applies only
    // while none of them is present.
    static func titleChangeScope(
        hasTabRails: Bool,
        hasPlaceholders: Bool,
        hasEventSubscribers: Bool
    ) -> ReconcileScope {
        hasTabRails || hasPlaceholders || hasEventSubscribers ? .fullScene : .bordersAndBars
    }

    func noteWorldChanged() {
        scheduleReconcile(.fullScene)
    }

    func noteBordersAndBarsChanged() {
        scheduleReconcile(.bordersAndBars)
    }

    func noteTitleChanged() {
        scheduleReconcile(
            Self.titleChangeScope(
                hasTabRails: !appliedScene.tabRails.isEmpty,
                hasPlaceholders: !appliedScene.placeholders.isEmpty,
                hasEventSubscribers: controller?.hasWindowOrLayoutEventSubscribers == true
            )
        )
    }

    func noteTitleInvalidation(_ scope: SessionSurfaceInvalidationScope) {
        switch scope {
        case .bars:
            scheduleReconcile(.barsOnly)
        case .border,
             .title:
            noteTitleChanged()
        case .full,
             .layoutEdge:
            noteInvalidation(scope)
        }
    }

    func runBarsAndIslandsReconcile() {
        guard let controller else { return }
        let world = WorldView(controller: controller)
        var desired = appliedScene
        desired.bars = world.hasStartedServices ? world.barSurfaces() : []
        desired.islands = world.hasStartedServices ? world.islandSurfaces() : []
        controller.workspaceBarManager.apply(desired.bars)
        controller.workspaceBarManager.applyIslands(desired.islands)
        controller.publishWorkspaceDataChanges(from: appliedScene, to: desired)
        updateAppliedBarsAndIslands(bars: desired.bars, islands: desired.islands)
    }

    func publishFullSceneWorkspaceDataChanges(
        to desired: borrowing DesiredSurfaceScene,
        on controller: WMController
    ) {
        let desiredWindowFlags = controller.hasWindowOrLayoutEventSubscribers
            ? controller.windowFlagSummaries() : nil
        controller.publishWorkspaceDataChanges(
            from: appliedScene,
            to: desired,
            previousWindowFlags: appliedWindowFlags,
            desiredWindowFlags: desiredWindowFlags
        )
        appliedWindowFlags = desiredWindowFlags
    }
}
