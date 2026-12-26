// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

@MainActor
final class WindowRestoreWorkspaceRuleTests: XCTestCase {
    private static let fullWidth = NiriContainerSizingState(
        width: .fixed(730),
        presetWidthIndex: 2,
        isFullWidth: true,
        savedWidth: .proportion(0.6),
        hasManualSingleWindowWidthOverride: false
    )

    func testTitleMatchKeepsTheRulesWorkspaceAndRestoresOnlyTheColumnWidth() throws {
        let session = try RelaunchFixture(restoresReopenedApps: false)
        let old = session.admit(pid: 901, windowId: 501, title: "Thread A", to: session.second)
        session.layout(session.second)
        try session.setColumnSizing(Self.fullWidth, of: old, in: session.second)
        session.layout(session.second)

        let fixture = try restarted(session)
        let relaunched = fixture.admitByRule(pid: 911, windowId: 511, title: "Thread A", to: fixture.third)

        XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.third)
        XCTAssertEqual(fixture.manager.restoreIntent(for: relaunched)?.niriPlacement?.hasColumnPosition, false)
        fixture.layout(fixture.third)
        XCTAssertEqual(fixture.engine?.containerSizingState(for: relaunched, in: fixture.third), Self.fullWidth)
    }

    func testLateTitleMatchKeepsTheRulesWorkspaceAcrossARekey() throws {
        let fixture = try restarted(savedSession(title: "Thread A"))
        let relaunched = fixture.admitByRule(pid: 911, windowId: 511, title: "Launch", to: fixture.third)
        let rekeyed = WindowToken(pid: 911, windowId: 512)
        XCTAssertNotNil(fixture.manager.rekeyWindow(
            from: relaunched,
            to: rekeyed,
            newAXRef: WindowAdmissionTestSupport.axRef(for: rekeyed),
            managedReplacementMetadata: fixture.metadata(title: "Launch", workspaceId: fixture.third)
        ))

        XCTAssertTrue(fixture.manager.updateManagedReplacementTitle("Thread A", for: rekeyed))

        XCTAssertEqual(fixture.manager.workspace(for: rekeyed), fixture.third)
    }

    func testSavedWorkspaceStillWinsOverTheRuleWhenOnlyOmniWMRestarted() throws {
        let fixture = try restarted(savedSession(title: "Thread A"))
        let same = fixture.admitByRule(pid: 901, windowId: 501, title: "Thread A", to: fixture.third)

        XCTAssertEqual(fixture.manager.workspace(for: same), fixture.second)
    }

    func testSavedWorkspaceStillWinsOverTheRuleWhileTheSwitchIsOn() throws {
        let fixture = try restarted(savedSession(title: "Thread A"), restoresReopenedApps: true)
        let relaunched = fixture.admitByRule(pid: 911, windowId: 511, title: "Thread A", to: fixture.third)

        XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.second)
    }

    func testWindowThatTheRuleDidNotPlaceStillReturnsToItsSavedWorkspace() throws {
        let fixture = try restarted(savedSession(title: "Thread A"))
        let relaunched = fixture.admit(
            pid: 911, windowId: 511, title: "Thread A", to: fixture.first,
            workspaceRule: WorkspaceRuleAssignment(workspaceId: fixture.third, placedWindow: false)
        )

        XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.second)
    }

    func testUntitledSavedWindowIsClaimedOnlyByAnUntitledWindowWhileTheSwitchIsOff() throws {
        let session = try savedSession(title: "")
        for (title, isClaimed) in [("Launch", false), ("", true)] {
            let fixture = try restarted(session)
            let relaunched = fixture.admit(pid: 911, windowId: 511, title: title, to: fixture.first)

            XCTAssertEqual(
                fixture.manager.workspace(for: relaunched), isClaimed ? fixture.second : fixture.first, title
            )
        }
    }

    func testWorkspaceRuleOutranksATitleMatchOnEveryAdmissionRoute() async throws {
        typealias Fixture = NiriInitialPlacementFixture
        let bundleId = "org.omniwm.fixture.restored-by-title"
        let saving = try Fixture()
        defer { saving.stop() }
        let old = saving.window(bundleId: bundleId)
        await saving.admit(old)
        XCTAssertEqual(saving.manager.workspace(for: old.token), saving.source)
        saving.manager.flushPersistedWindowRestoreCatalogNow()
        let entries = saving.controller.settings.loadPersistedWindowRestoreCatalog().entries.map {
            PersistedWindowRestoreEntry(key: $0.key, identity: nil, restoreIntent: $0.restoreIntent)
        }
        XCTAssertEqual(entries.map(\.restoreIntent.workspaceName), [Fixture.primaryName])

        for route in Fixture.AdmissionRoute.allCases {
            let fixture = try Fixture(bootRestoreCatalog: PersistedWindowRestoreCatalog(entries: entries))
            defer { fixture.stop() }
            try await fixture.script.load("""
            omniwm.rule({bundleId = "\(bundleId)", layout = "tile", assignToWorkspace = "\(Fixture.secondaryName)"})
            """)
            let relaunched = fixture.window(bundleId: bundleId)
            switch route {
            case .create:
                await fixture.admit(relaunched)
            case .focused:
                fixture.captureCreate(relaunched)
                fixture.finishViaFocus(relaunched)
            case .rescan:
                fixture.captureCreate(relaunched)
                fixture.finishViaRescan(relaunched)
            }

            XCTAssertEqual(fixture.manager.workspace(for: relaunched.token), fixture.destination, "\(route)")
            XCTAssertEqual(fixture.manager.persistedRestoreCatalogStore.consumedBootEntries.count, 1, "\(route)")
        }
    }

    func testChangedRuleOutranksTheSavedWorkspaceOfARebootedWindowWhileTheSwitchIsOn() throws {
        for title in ["Thread A", "Renamed"] {
            let session = try RelaunchFixture()
            _ = session.admitByRule(pid: 901, windowId: 501, title: "Thread A", to: session.second)

            let fixture = try restarted(session, restoresReopenedApps: true)
            let relaunched = fixture.admitByRule(pid: 911, windowId: 511, title: title, to: fixture.third)

            XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.third, title)
        }
    }

    func testUnchangedRuleStillYieldsToTheWorkspaceTheWindowWasMovedTo() throws {
        let session = try RelaunchFixture()
        let old = session.admitByRule(pid: 901, windowId: 501, title: "Thread A", to: session.second)
        session.manager.setWorkspace(for: old, to: session.third)

        let fixture = try restarted(session, restoresReopenedApps: true)
        let relaunched = fixture.admitByRule(pid: 911, windowId: 511, title: "Thread A", to: fixture.second)

        XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.third)
    }

    func testChangedRuleKeepsASkippedWindowOffTheOldRuleWorkspace() throws {
        let session = try RelaunchFixture(restoresReopenedApps: false)
        _ = session.admitByRule(pid: 901, windowId: 501, title: "Thread A", to: session.second)

        for (rule, isKept) in [("3", true), ("2", false)] {
            let fixture = try restarted(session)
            let ruleWorkspace = rule == "3" ? fixture.third : fixture.second
            let relaunched = fixture.admit(
                pid: 911, windowId: 511, title: "Thread A", to: fixture.first,
                workspaceRule: WorkspaceRuleAssignment(workspaceId: ruleWorkspace, placedWindow: false)
            )

            XCTAssertEqual(
                fixture.manager.workspace(for: relaunched), isKept ? fixture.first : fixture.second, rule
            )
        }
    }

    func testChangedRuleOutranksADepartedWindowOfARelaunchedApp() throws {
        for changesRule in [false, true] {
            let fixture = try RelaunchFixture()
            let old = fixture.admitByRule(pid: 901, windowId: 501, title: "Thread A", to: fixture.second)
            fixture.manager.setWorkspace(for: old, to: fixture.first)
            fixture.controller.axEventHandler.handleAppTerminated(pid: 901)
            let ruleWorkspace = changesRule ? fixture.third : fixture.second
            let relaunched = fixture.admitByRule(pid: 902, windowId: 502, title: "Thread A", to: ruleWorkspace)

            XCTAssertEqual(
                fixture.manager.workspace(for: relaunched), changesRule ? fixture.third : fixture.first,
                "\(changesRule)"
            )
        }
    }

    func testWindowRestoredByAnOmniWMRestartRemembersTheRuleThatPlacedIt() throws {
        let session = try RelaunchFixture()
        _ = session.admitByRule(pid: 901, windowId: 501, title: "Thread A", to: session.second)
        let restartedOmniWM = try restarted(session, restoresReopenedApps: true)
        let same = restartedOmniWM.admitByRule(
            pid: 901, windowId: 501, title: "Thread A", to: restartedOmniWM.third
        )
        XCTAssertEqual(restartedOmniWM.manager.workspace(for: same), restartedOmniWM.second)

        let rebooted = try restarted(restartedOmniWM, restoresReopenedApps: true)
        let relaunched = rebooted.admitByRule(pid: 911, windowId: 511, title: "Thread A", to: rebooted.third)

        XCTAssertEqual(rebooted.manager.workspace(for: relaunched), rebooted.third)
    }

    func testRenumberedWorkspaceRowIsFoundByItsConfigurationIdentity() throws {
        let session = try savedSession(title: "Thread A")
        let fixture = try restarted(session)
        let settings = fixture.controller.settings
        settings.workspaces.configurations = settings.workspaces.configurations.map {
            let name = ["2": "3", "3": "2"][$0.name] ?? $0.name
            return WorkspaceConfiguration(
                id: $0.id, name: name, displayName: $0.displayName,
                monitorAssignment: $0.monitorAssignment, layoutType: $0.layoutType
            )
        }
        fixture.manager.applySettings()
        let relaunched = fixture.admit(pid: 911, windowId: 511, title: "Thread A", to: fixture.first)

        XCTAssertEqual(try fixture.name(of: fixture.second), "3")
        XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.second)
    }

    func testRemovedWorkspaceRowFallsBackToTheSavedName() throws {
        let session = try savedSession(title: "Thread A")
        let fixture = try restarted(session)
        let settings = fixture.controller.settings
        settings.workspaces.configurations = settings.workspaces.configurations.map {
            WorkspaceConfiguration(name: $0.name, monitorAssignment: $0.monitorAssignment, layoutType: $0.layoutType)
        }
        fixture.manager.applySettings()
        let relaunched = fixture.admit(pid: 911, windowId: 511, title: "Thread A", to: fixture.first)

        XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.second)
    }

    func testLateTitleMatchMovesAWindowOnlyWhileItsProcessIsStarting() throws {
        let session = try savedSession(title: "Thread A")
        let limit = PersistedRestoreCatalogStore.relaunchClaimPeriod
        for (delay, isMoved) in [(limit, true), (limit + .milliseconds(1), false)] {
            let fixture = try restarted(session)
            let relaunched = fixture.admit(pid: 911, windowId: 511, title: "Launch", to: fixture.first)
            fixture.clock.now += delay

            XCTAssertTrue(fixture.manager.updateManagedReplacementTitle("Thread A", for: relaunched))

            XCTAssertEqual(
                fixture.manager.workspace(for: relaunched), isMoved ? fixture.second : fixture.first, "\(delay)"
            )
        }
    }

    func testLateTitleMatchLeavesAWindowThatWasMovedToAnotherWorkspace() throws {
        let fixture = try restarted(savedSession(title: "Thread A"))
        let relaunched = fixture.admit(pid: 911, windowId: 511, title: "Launch", to: fixture.first)
        fixture.manager.setWorkspace(for: relaunched, to: fixture.third)

        XCTAssertTrue(fixture.manager.updateManagedReplacementTitle("Thread A", for: relaunched))

        XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.third)
    }

    func testNewWindowOfALongRunningProcessStaysWhereItOpens() throws {
        for restoresReopenedApps in [false, true] {
            let fixture = try restarted(savedSession(title: "New Tab"), restoresReopenedApps: restoresReopenedApps)
            _ = fixture.admit(pid: 911, windowId: 511, title: "Launch", to: fixture.first)
            fixture.clock.now += PersistedRestoreCatalogStore.relaunchClaimPeriod + .milliseconds(1)
            let opened = fixture.admit(pid: 911, windowId: 512, title: "New Tab", to: fixture.third)
            XCTAssertEqual(fixture.manager.workspace(for: opened), fixture.third, "\(restoresReopenedApps)")

            fixture.controller.axEventHandler.handleAppTerminated(pid: 911)
            let relaunched = fixture.admit(pid: 911, windowId: 513, title: "New Tab", to: fixture.first)

            XCTAssertEqual(fixture.manager.workspace(for: relaunched), fixture.second, "\(restoresReopenedApps)")
        }
    }

    func testBootEntryIsClaimedUnderAnotherTitleOnlyWhileTheProcessIsStarting() throws {
        let session = try savedSession(title: "Thread A")
        let limit = PersistedRestoreCatalogStore.relaunchClaimPeriod
        for (delay, isRestored) in [(limit, true), (limit + .milliseconds(1), false)] {
            let fixture = try restarted(session, restoresReopenedApps: true)
            XCTAssertTrue(fixture.manager.persistedRestoreCatalogStore.noteSighted(
                WindowToken(pid: 911, windowId: 510)
            ))
            fixture.clock.now += delay
            let opened = fixture.admit(pid: 911, windowId: 511, title: "Renamed", to: fixture.first)

            XCTAssertEqual(
                fixture.manager.workspace(for: opened), isRestored ? fixture.second : fixture.first, "\(delay)"
            )
        }
    }

    private func savedSession(title: String) throws -> RelaunchFixture {
        let session = try RelaunchFixture(restoresReopenedApps: false)
        _ = session.admit(pid: 901, windowId: 501, title: title, to: session.second)
        return session
    }

    private func restarted(
        _ session: RelaunchFixture, restoresReopenedApps: Bool = false
    ) throws -> RelaunchFixture {
        session.manager.flushPersistedWindowRestoreCatalogNow()
        return try RelaunchFixture(
            bootRestoreCatalog: session.controller.settings.loadPersistedWindowRestoreCatalog(),
            restoresReopenedApps: restoresReopenedApps
        )
    }
}
