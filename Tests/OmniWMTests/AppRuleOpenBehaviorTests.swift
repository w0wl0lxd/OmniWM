// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class AppRuleOpenBehaviorTests: XCTestCase {
    private func facts(bundleId: String, title: String? = nil) -> WindowRuleFacts {
        WindowRuleFacts(
            appName: "Test",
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
                bundleId: bundleId,
                attributeFetchSucceeded: true,
                isMain: false,
                isModal: false
            ),
            sizeConstraints: nil,
            windowServer: nil
        )
    }

    private func decision(_ engine: WindowRuleEngine, bundleId: String, title: String? = nil) -> WindowDecision {
        engine.decision(for: facts(bundleId: bundleId, title: title), token: nil, appFullscreen: false)
    }

    func testNewFieldsRoundTripThroughTOML() throws {
        let rule = AppRule(
            bundleId: "com.test.app",
            maxWidth: 1200,
            maxHeight: 800,
            assignToMonitor: "secondary",
            initialState: .maximizeColumn,
            border: .off
        )
        var export = SettingsExport.defaults()
        export.appRules = [rule]

        let data = try SettingsTOMLCodec.encode(export)
        let toml = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(toml.contains("maxWidth = 1200"))
        XCTAssertTrue(toml.contains("assignToMonitor = \"secondary\""))
        XCTAssertTrue(toml.contains("initialState = \"maximizeColumn\""))
        XCTAssertTrue(toml.contains("border = \"off\""))
        XCTAssertEqual(try SettingsTOMLCodec.decode(data).appRules.first, rule)
    }

    func testUnsetFieldsAreOmittedFromTOML() throws {
        var export = SettingsExport.defaults()
        export.appRules = [AppRule(bundleId: "com.test.app", layout: .float)]

        let toml = try XCTUnwrap(String(data: SettingsTOMLCodec.encode(export), encoding: .utf8))
        for key in ["maxWidth", "maxHeight", "assignToMonitor", "initialState", "border"] {
            XCTAssertFalse(toml.contains("\(key) ="), key)
        }
    }

    func testEachNewFieldCountsAsAnEffectOnlyWhenValid() {
        XCTAssertTrue(AppRule(bundleId: "a", maxWidth: 900).hasEffect)
        XCTAssertTrue(AppRule(bundleId: "a", maxHeight: 900).hasEffect)
        XCTAssertTrue(AppRule(bundleId: "a", assignToMonitor: "main").hasEffect)
        XCTAssertTrue(AppRule(bundleId: "a", initialState: .maximizeColumn).hasEffect)
        XCTAssertTrue(AppRule(bundleId: "a", border: .off).hasEffect)

        XCTAssertFalse(AppRule(bundleId: "a", maxWidth: 0).hasEffect)
        XCTAssertFalse(AppRule(bundleId: "a", maxHeight: -4).hasEffect)
        XCTAssertFalse(AppRule(bundleId: "a", maxWidth: .nan).hasEffect)
        XCTAssertFalse(AppRule(bundleId: "a", assignToMonitor: "  ").hasEffect)
        XCTAssertFalse(AppRule(bundleId: "a", initialState: .normal).hasEffect)
        XCTAssertFalse(AppRule(bundleId: "a", border: .auto).hasEffect)
        XCTAssertTrue(AppRule(bundleId: "a", border: .auto).hasAnyRule)
    }

    func testDraftRoundTripsTheNewFields() {
        let rule = AppRule(
            bundleId: "com.test.app",
            maxWidth: 1000,
            maxHeight: 700,
            assignToMonitor: " DELL ",
            initialState: .maximizeColumn,
            border: .off
        )
        let draft = AppRuleDraft(rule: rule)

        XCTAssertTrue(draft.maxWidthEnabled)
        XCTAssertTrue(draft.maxHeightEnabled)
        XCTAssertTrue(draft.assignToMonitorEnabled)
        XCTAssertTrue(draft.maximizeColumnEnabled)
        XCTAssertTrue(draft.borderOff)
        XCTAssertNil(draft.maxSizeError)

        let rebuilt = draft.makeRule(id: rule.id)
        XCTAssertEqual(rebuilt.maxWidth, 1000)
        XCTAssertEqual(rebuilt.maxHeight, 700)
        XCTAssertEqual(rebuilt.assignedMonitorName, "DELL")
        XCTAssertEqual(rebuilt.initialState, .maximizeColumn)
        XCTAssertEqual(rebuilt.border, .off)
    }

    func testDraftRejectsNonPositiveMaximumSize() {
        var draft = AppRuleDraft(id: UUID(), bundleId: "com.test.app")
        draft.maxWidthEnabled = true
        draft.maxWidth = 0
        XCTAssertNotNil(draft.maxSizeError)
        draft.maxWidth = 800
        XCTAssertNil(draft.maxSizeError)
        draft.maxHeightEnabled = true
        draft.maxHeight = .nan
        XCTAssertNotNil(draft.maxSizeError)
    }

    func testEngineReportsEffectsHintsAndProvenanceForTheNewFields() {
        let engine = WindowRuleEngine()
        let rule = AppRule(
            bundleId: "com.test.app",
            maxWidth: 1000,
            maxHeight: 600,
            assignToMonitor: "secondary",
            initialState: .maximizeColumn,
            border: .off
        )
        engine.rebuild(rules: [rule])

        let result = decision(engine, bundleId: "com.test.app")

        XCTAssertEqual(result.ruleEffects.maxWidth, 1000)
        XCTAssertEqual(result.ruleEffects.maxHeight, 600)
        XCTAssertTrue(result.ruleEffects.hidesBorder)
        XCTAssertEqual(result.assignToMonitor, "secondary")
        XCTAssertTrue(result.admissionHints.initialNiriColumnMaximized)
        XCTAssertEqual(result.ruleProvenance.maxWidth, rule.id)
        XCTAssertEqual(result.ruleProvenance.maxHeight, rule.id)
        XCTAssertEqual(result.ruleProvenance.monitor, rule.id)
        XCTAssertEqual(result.ruleProvenance.initialState, rule.id)
        XCTAssertEqual(result.ruleProvenance.border, rule.id)
    }

    func testMostSpecificRuleWinsEachNewField() {
        let engine = WindowRuleEngine()
        let general = AppRule(bundleId: "com.test.app", maxWidth: 1400, assignToMonitor: "main")
        let specific = AppRule(bundleId: "com.test.app", titleSubstring: "Editor", maxWidth: 900)
        engine.rebuild(rules: [general, specific])

        let titled = decision(engine, bundleId: "com.test.app", title: "Editor")
        XCTAssertEqual(titled.ruleEffects.maxWidth, 900)
        XCTAssertEqual(titled.ruleProvenance.maxWidth, specific.id)
        XCTAssertEqual(titled.assignToMonitor, "main")
        XCTAssertEqual(titled.ruleProvenance.monitor, general.id)
    }

    func testBorderAutoRuleDoesNotHideTheBorder() {
        let engine = WindowRuleEngine()
        engine.rebuild(rules: [AppRule(bundleId: "com.test.app", layout: .float, border: .auto)])

        let result = decision(engine, bundleId: "com.test.app")

        XCTAssertFalse(result.ruleEffects.hidesBorder)
        XCTAssertNil(result.ruleProvenance.border)
    }

    func testScratchpadRuleIgnoresTheMonitorRule() {
        let engine = WindowRuleEngine()
        engine.rebuild(rules: [AppRule(bundleId: "com.test.app", assignToMonitor: "main", scratchpad: 2)])

        let result = decision(engine, bundleId: "com.test.app")

        XCTAssertNil(result.assignToMonitor)
        XCTAssertNil(result.ruleProvenance.monitor)
    }

    func testRuleMaximumLowersTheObservedMaximumAndKeepsTheLowerValue() {
        let effects = ManagedWindowRuleEffects(minWidth: 300, maxWidth: 1000, maxHeight: 700)

        var unbounded = WindowSizeConstraints.unconstrained
        effects.apply(to: &unbounded)
        XCTAssertEqual(unbounded.minSize.width, 300)
        XCTAssertEqual(unbounded.maxSize, CGSize(width: 1000, height: 700))

        var tighter = WindowSizeConstraints(
            minSize: CGSize(width: 1, height: 1), maxSize: CGSize(width: 800, height: 900), isFixed: false
        )
        effects.apply(to: &tighter)
        XCTAssertEqual(tighter.maxSize, CGSize(width: 800, height: 700))

        var untouched = WindowSizeConstraints.unconstrained
        ManagedWindowRuleEffects.none.apply(to: &untouched)
        XCTAssertEqual(untouched, .unconstrained)
    }

    func testIPCReplaceKeepsFieldsThatTheIPCShapeDoesNotCarry() {
        let existing = AppRule(
            bundleId: "com.test.app",
            maxWidth: 1000,
            assignToMonitor: "secondary",
            initialState: .maximizeColumn,
            border: .off
        )
        let definition = IPCRuleDefinition(bundleId: "com.test.app", layout: .float)

        let replaced = IPCRuleProjection.appRule(from: definition, id: existing.id, keepingFieldsOf: existing)

        XCTAssertEqual(replaced.effectiveLayoutAction, .float)
        XCTAssertEqual(replaced.maxWidth, 1000)
        XCTAssertEqual(replaced.assignToMonitor, "secondary")
        XCTAssertEqual(replaced.initialState, .maximizeColumn)
        XCTAssertEqual(replaced.border, .off)
        XCTAssertNil(IPCRuleProjection.appRule(from: definition, id: existing.id).maxWidth)
    }

    func testIPCSnapshotOfAnOpenBehaviorOnlyRuleIsValid() {
        let rule = AppRule(bundleId: "com.test.app", border: .off)
        let snapshot = IPCRuleProjection.snapshot(from: rule, position: 1, invalidRegexMessagesByRuleId: [:])
        XCTAssertTrue(snapshot.isValid)
    }

    func testInitialMaximizedSizingStateBuildsAFullWidthColumnThatRestoresTheDefault() throws {
        let engine = NiriLayoutEngine()
        let workspaceId = WorkspaceDescriptor.ID()
        engine.defaultContainerPrimarySpan = 0.5
        let state = engine.initialMaximizedContainerSizingState(in: workspaceId)

        _ = engine.addWindow(
            token: WindowToken(pid: 1, windowId: 1),
            to: workspaceId,
            afterSelection: nil,
            containerSizingState: state
        )

        let column = try XCTUnwrap(engine.columns(in: workspaceId).first)
        XCTAssertTrue(column.isFullWidth)
        XCTAssertEqual(state, engine.initialMaximizedContainerSizingState(in: workspaceId))
        XCTAssertEqual(state.savedWidth, state.width)
    }

    func testMonitorRulePlacesANewWindowOnTheActiveWorkspaceOfThatMonitor() throws {
        let first = NiriGatherFixture.monitor(displayId: 74_301)
        let second = NiriGatherFixture.monitor(displayId: 74_302, x: 1_200)
        let fixture = try NiriGatherFixture(
            prefix: "AppRuleMonitorPlacement",
            monitors: [first, second],
            workspaces: [.init(name: "1", monitor: first), .init(name: "2", monitor: second)]
        )
        let manager = fixture.manager
        XCTAssertTrue(manager.setActiveWorkspace(fixture.workspace("1"), on: first.id))
        XCTAssertTrue(manager.setActiveWorkspace(fixture.workspace("2"), on: second.id))
        let token = WindowToken(pid: 74_310, windowId: 74_311)
        let axRef = WindowAdmissionTestSupport.axRef(for: token)

        let onMonitor = fixture.controller.resolveWorkspaceForNewWindow(
            monitorName: second.name,
            axRef: axRef,
            pid: token.pid,
            placementMode: .tiling,
            fallbackWorkspaceId: fixture.workspace("1")
        )
        XCTAssertEqual(onMonitor.workspaceId, fixture.workspace("2"))
        XCTAssertEqual(onMonitor.rung, .workspaceRule)

        let workspaceWins = fixture.controller.resolveWorkspaceForNewWindow(
            workspaceName: "1",
            monitorName: second.name,
            axRef: axRef,
            pid: token.pid,
            placementMode: .tiling,
            fallbackWorkspaceId: fixture.workspace("2")
        )
        XCTAssertEqual(workspaceWins.workspaceId, fixture.workspace("1"))

        let unknown = fixture.controller.resolveWorkspaceForNewWindow(
            monitorName: "No Such Display",
            axRef: axRef,
            pid: token.pid,
            placementMode: .tiling,
            fallbackWorkspaceId: fixture.workspace("1")
        )
        XCTAssertNotEqual(unknown.rung, .workspaceRule)
    }

    func testMonitorRuleAppliesWhenTheWorkspaceRuleCannotPlaceTheWindow() throws {
        let first = NiriGatherFixture.monitor(displayId: 74_321)
        let second = NiriGatherFixture.monitor(displayId: 74_322, x: 1_200)
        let fixture = try NiriGatherFixture(
            prefix: "AppRuleMonitorFallback",
            monitors: [first, second],
            workspaces: [.init(name: "1", monitor: first), .init(name: "2", monitor: second)]
        )
        let manager = fixture.manager
        XCTAssertTrue(manager.setActiveWorkspace(fixture.workspace("1"), on: first.id))
        XCTAssertTrue(manager.setActiveWorkspace(fixture.workspace("2"), on: second.id))
        let token = WindowToken(pid: 74_330, windowId: 74_331)
        let axRef = WindowAdmissionTestSupport.axRef(for: token)

        let result = fixture.controller.resolveWorkspaceForNewWindow(
            workspaceName: "NoSuchWorkspace",
            monitorName: second.name,
            axRef: axRef,
            pid: token.pid,
            placementMode: .tiling,
            fallbackWorkspaceId: fixture.workspace("1")
        )
        XCTAssertEqual(result.workspaceId, fixture.workspace("2"))
        XCTAssertEqual(result.rung, .workspaceRule)
    }

    func testMonitorRuleMatchesPositionWords() throws {
        let first = NiriGatherFixture.monitor(displayId: 74_341)
        let second = NiriGatherFixture.monitor(displayId: 74_342, x: 1_200)
        let fixture = try NiriGatherFixture(
            prefix: "AppRuleMonitorWords",
            monitors: [first, second],
            workspaces: [.init(name: "1", monitor: first), .init(name: "2", monitor: second)]
        )
        let resolver = fixture.controller.placementResolver
        let main = try XCTUnwrap(resolver.monitorForRule(named: "main"))
        let secondary = try XCTUnwrap(resolver.monitorForRule(named: "Secondary"))
        XCTAssertNotEqual(main.id, secondary.id)
        XCTAssertNil(resolver.monitorForRule(named: "tertiary"))
        XCTAssertNil(resolver.monitorForRule(named: "No Such Display"))
    }
}
