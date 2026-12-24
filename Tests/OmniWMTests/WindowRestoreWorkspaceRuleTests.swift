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
