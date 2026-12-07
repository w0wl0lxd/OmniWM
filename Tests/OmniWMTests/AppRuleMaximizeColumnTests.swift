// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class AppRuleMaximizeColumnTests: XCTestCase {
    private static let bundleId = "com.example.maximize-column"
    private static let token = WindowToken(pid: 764_971, windowId: 764_972)
    private let workingFrame = CGRect(x: 0, y: 0, width: 1200, height: 800)

    private func reportRuleDecision(title: String, in controller: WMController) {
        let evaluation = WMController.WindowDecisionEvaluation(
            token: Self.token,
            facts: WindowRuleFacts(
                appName: nil,
                ax: AXWindowFacts(
                    role: kAXWindowRole as String,
                    subrole: kAXStandardWindowSubrole as String,
                    title: title,
                    hasCloseButton: true,
                    hasFullscreenButton: true,
                    fullscreenButtonEnabled: true,
                    hasZoomButton: true,
                    hasMinimizeButton: true,
                    appPolicy: .regular,
                    bundleId: Self.bundleId,
                    attributeFetchSucceeded: true
                ),
                sizeConstraints: nil,
                windowServer: nil
            ),
            decision: WindowDecision(
                disposition: .managed,
                source: .userRule(UUID()),
                layoutDecisionKind: .explicitLayout,
                workspaceName: nil,
                ruleEffects: .none,
                admissionHints: ManagedWindowAdmissionHints(initialNiriColumnMaximized: true),
                ruleProvenance: .none,
                heuristicReasons: [],
                deferredReason: nil
            ),
            appFullscreen: false,
            manualOverride: nil,
            admissionGeometry: nil
        )
        controller.windowDispositionEvaluationForTests = { _ in evaluation }
        controller.axEventHandler.windowInfoBatchProvider = { _ in [:] }
    }

    private func toggleFullWidth(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController
    ) {
        var state = ViewportState()
        controller.workspaceManager.withEngineMutationScope {
            engine.toggleContainerFullPrimarySpan(
                column,
                context: .init(
                    workspaceId: workspaceId,
                    motion: .disabled,
                    workingFrame: workingFrame,
                    gaps: 12,
                    orientation: .horizontal
                ),
                state: &state
            )
        }
    }

    func testALaterTitleChangeDoesNotMaximizeTheColumnAgain() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.niriLayoutHandler.enableNiriLayout()
        let metadata = ManagedReplacementMetadata(
            bundleId: Self.bundleId,
            workspaceId: workspaceId,
            mode: .tiling,
            role: kAXWindowRole as String,
            subrole: kAXStandardWindowSubrole as String,
            title: "Loading",
            windowLevel: 0
        )
        _ = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(Self.token.pid), windowId: Self.token.windowId),
            pid: Self.token.pid,
            windowId: Self.token.windowId,
            to: workspaceId,
            admissionHints: ManagedWindowAdmissionHints(initialNiriColumnMaximized: true),
            managedReplacementMetadata: metadata
        )
        let engine = try XCTUnwrap(controller.niriEngine)

        _ = controller.workspaceManager.withEngineMutationScope {
            controller.niriLayoutHandler.layoutWithNiriEngine(activeWorkspaces: [workspaceId])
        }
        let column = try XCTUnwrap(engine.columns(in: workspaceId).first)
        XCTAssertTrue(column.isFullWidth)

        toggleFullWidth(column, in: workspaceId, engine: engine, controller: controller)
        XCTAssertFalse(column.isFullWidth)
        let restoredWidth = column.width

        reportRuleDecision(title: "Renamed", in: controller)
        let outcome = await controller.reevaluateWindowRules(for: [.window(Self.token)])
        XCTAssertTrue(outcome.evaluatedAnyWindow)
        XCTAssertEqual(controller.workspaceManager.managedReplacementMetadata(for: Self.token)?.title, "Renamed")

        _ = controller.workspaceManager.withEngineMutationScope {
            controller.niriLayoutHandler.layoutWithNiriEngine(activeWorkspaces: [workspaceId])
        }

        let columns = engine.columns(in: workspaceId)
        XCTAssertEqual(columns.count, 1)
        XCTAssertFalse(columns[0].isFullWidth)
        XCTAssertEqual(columns[0].width, restoredWidth)
    }
}
