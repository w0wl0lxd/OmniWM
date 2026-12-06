// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class SurfaceReconcilePassCounterTests: XCTestCase {
    func testPassCountersRecordTheScopeThatRan() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcilePassCounters")
        let reconciler = controller.surfaceReconciler
        reconciler.reconcileNow()
        let baseline = reconciler.passCounters

        reconciler.noteBorderChanged()
        reconciler.reconcileNow()
        reconciler.noteBordersAndBarsChanged()
        reconciler.reconcileNow()
        reconciler.noteWorldChanged()
        reconciler.reconcileNow()

        let counters = reconciler.passCounters
        XCTAssertEqual(counters.borderOnly, baseline.borderOnly + 1)
        XCTAssertEqual(counters.bordersAndBars, baseline.bordersAndBars + 1)
        XCTAssertEqual(counters.fullScene, baseline.fullScene + 1)
        XCTAssertEqual(counters.total, baseline.total + 3)
    }

    func testCoalescedNotesCountOnePassAtTheWidestScope() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcilePassCounters")
        let reconciler = controller.surfaceReconciler
        reconciler.reconcileNow()
        let baseline = reconciler.passCounters

        reconciler.noteBorderChanged()
        reconciler.noteWorldChanged()
        reconciler.noteBorderChanged()
        reconciler.reconcileNow()

        let counters = reconciler.passCounters
        XCTAssertEqual(counters.fullScene, baseline.fullScene + 1)
        XCTAssertEqual(counters.borderOnly, baseline.borderOnly)
        XCTAssertEqual(counters.total, baseline.total + 1)
    }

    func testCountersFormatAndReset() {
        var counters = ReconcilePassCounters()
        counters.record(.borderOnly)
        counters.record(.fullScene)
        counters.record(.fullScene)

        XCTAssertEqual(counters.formatted(), "borderOnly=1 bordersAndBars=0 fullScene=2 total=3")
        counters.reset()
        XCTAssertEqual(counters, ReconcilePassCounters())
    }

    func testRuntimeDiagnosticsReportCarriesThePassCounters() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcilePassCounters")
        controller.surfaceReconciler.noteWorldChanged()
        controller.surfaceReconciler.reconcileNow()

        let report = RuntimeDiagnosticsReport.build(controller, traceLimit: 0)

        XCTAssertTrue(report.contains("== Surface Reconcile Passes =="))
        XCTAssertTrue(report.contains("fullScene="))
    }

    func testTitleChangeScopeNarrowsOnlyWhenNothingElseShowsTitles() {
        func scope(
            tabRails: Bool = false,
            placeholders: Bool = false,
            subscribers: Bool = false
        ) -> SurfaceReconciler.ReconcileScope {
            SurfaceReconciler.titleChangeScope(
                hasTabRails: tabRails,
                hasPlaceholders: placeholders,
                hasEventSubscribers: subscribers
            )
        }

        XCTAssertEqual(scope(), .bordersAndBars)
        XCTAssertEqual(scope(tabRails: true), .fullScene)
        XCTAssertEqual(scope(placeholders: true), .fullScene)
        XCTAssertEqual(scope(subscribers: true), .fullScene)
    }

    func testNoteTitleChangedSchedulesBarsOnlyForAnEmptyScene() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcilePassCounters")
        let reconciler = controller.surfaceReconciler
        reconciler.reconcileNow()

        reconciler.noteTitleChanged()

        XCTAssertEqual(reconciler.pendingReconcileScope, .bordersAndBars)
        reconciler.reconcileNow()
    }

    func testTitleInvalidationScopeMapsToTheNarrowReconcile() {
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcilePassCounters")
        let reconciler = controller.surfaceReconciler
        reconciler.reconcileNow()

        reconciler.noteInvalidation(.title)

        XCTAssertEqual(reconciler.pendingReconcileScope, .bordersAndBars)
        reconciler.noteInvalidation(.full)
        XCTAssertEqual(reconciler.pendingReconcileScope, .fullScene)
        reconciler.reconcileNow()
    }

    func testTitleEventSchedulesNoFullSceneWhenRulesIgnoreTitles() throws {
        let fixture = try titleFixture(bundleId: "com.omniwm.tests.title-scope")
        defer { stop(fixture.controller) }
        let reconciler = fixture.controller.surfaceReconciler
        let baseline = reconciler.passCounters

        fixture.controller.axEventHandler.handleWindowTitleChanged(
            windowId: UInt32(fixture.token.windowId),
            pid: fixture.token.pid
        )

        XCTAssertEqual(
            fixture.controller.workspaceManager.managedReplacementMetadata(for: fixture.token)?.title,
            "Renamed"
        )
        XCTAssertEqual(reconciler.pendingReconcileScope, .bordersAndBars)
        reconciler.reconcileNow()
        XCTAssertEqual(reconciler.passCounters.fullScene, baseline.fullScene)
        XCTAssertEqual(reconciler.passCounters.bordersAndBars, baseline.bordersAndBars + 1)
    }

    func testNarrowTitlePassLeavesBarsAndIslandsAsAFullDerivationWouldDraw() throws {
        let fixture = try titleFixture(bundleId: "com.omniwm.tests.title-scope")
        defer { stop(fixture.controller) }
        let reconciler = fixture.controller.surfaceReconciler

        fixture.controller.axEventHandler.handleWindowTitleChanged(
            windowId: UInt32(fixture.token.windowId),
            pid: fixture.token.pid
        )
        XCTAssertEqual(reconciler.pendingReconcileScope, .bordersAndBars)
        reconciler.reconcileNow()

        let world = WorldView(controller: fixture.controller)
        XCTAssertEqual(reconciler.appliedScene.bars, world.hasStartedServices ? world.barSurfaces() : [])
        XCTAssertEqual(reconciler.appliedScene.islands, world.hasStartedServices ? world.islandSurfaces() : [])
    }

    func testTitleEventKeepsFullSceneWhenRulesReadTheTitle() throws {
        let fixture = try titleFixture(bundleId: nil)
        defer { stop(fixture.controller) }

        fixture.controller.axEventHandler.handleWindowTitleChanged(
            windowId: UInt32(fixture.token.windowId),
            pid: fixture.token.pid
        )

        XCTAssertEqual(fixture.controller.surfaceReconciler.pendingReconcileScope, .fullScene)
        fixture.controller.surfaceReconciler.reconcileNow()
    }

    private struct TitleFixture {
        let controller: WMController
        let token: WindowToken
    }

    private func titleFixture(bundleId: String?) throws -> TitleFixture {
        let pid: pid_t = 702_001
        let windowId = 802_001
        let controller = WindowAdmissionTestSupport.controller(prefix: "SurfaceReconcilePassCounters")
        controller.eventIntake.open(sink: controller.eventInterpreter)
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        let token = WindowToken(pid: pid, windowId: windowId)
        _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        _ = controller.workspaceManager.setManagedReplacementMetadata(
            ManagedReplacementMetadata(
                bundleId: bundleId,
                workspaceId: workspaceId,
                mode: .tiling,
                role: nil,
                subrole: nil,
                title: "Original",
                windowLevel: 0,
                parentWindowId: nil,
                frame: CGRect(x: 0, y: 0, width: 800, height: 600)
            ),
            for: token
        )
        controller.axEventHandler.windowTitleProvider = { _ in "Renamed" }
        controller.surfaceReconciler.reconcileNow()
        return TitleFixture(controller: controller, token: token)
    }

    private func stop(_ controller: WMController) {
        controller.factResolver.stop()
        controller.deadlineWheel.stop()
        controller.eventIntake.close()
    }
}
