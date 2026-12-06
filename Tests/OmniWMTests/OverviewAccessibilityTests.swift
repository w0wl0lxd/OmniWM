// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class OverviewAccessibilityTests: XCTestCase {
    private struct Fixture {
        let layout: OverviewLayout
        let first: OverviewWindowItem
        let second: OverviewWindowItem
        let firstSection: UUID
        let secondSection: UUID
    }

    private func window(_ id: UInt32, workspace: UUID, appName: String, title: String) -> OverviewWindowItem {
        OverviewWindowItem(
            handle: WindowHandle(id: WindowToken(pid: 1, windowId: Int(id))),
            windowId: Int(id),
            workspaceId: workspace,
            title: title,
            appName: appName,
            appIcon: nil,
            originalFrame: CGRect(x: 0, y: 0, width: 600, height: 400),
            overviewFrame: CGRect(x: 100, y: 100, width: 200, height: 140),
            matchesSearch: true
        )
    }

    private func fixture() -> Fixture {
        let firstId = UUID()
        let secondId = UUID()
        let first = window(1, workspace: firstId, appName: "Safari", title: "Docs")
        let second = window(2, workspace: secondId, appName: "Notes", title: "")
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        func section(_ id: UUID, _ name: String, _ item: OverviewWindowItem, active: Bool) -> OverviewWorkspaceSection {
            OverviewWorkspaceSection(
                workspaceId: id,
                name: name,
                windows: [item],
                sectionFrame: frame,
                labelFrame: .zero,
                gridFrame: frame,
                isActive: active
            )
        }
        var layout = OverviewLayout()
        layout.replaceWorkspaceSections([
            section(firstId, "Web", first, active: true),
            section(secondId, "Writing", second, active: false)
        ])
        return Fixture(layout: layout, first: first, second: second, firstSection: firstId, secondSection: secondId)
    }

    func testSectionsLabelWindowsAndMarkOnlyTheActiveWorkspace() {
        let fixture = fixture()

        let sections = OverviewAccessibility.sections(in: fixture.layout, selection: .window(fixture.first.handle))

        XCTAssertEqual(sections.map(\.label), ["Web", "Writing"])
        XCTAssertEqual(sections.map(\.isActive), [true, false])
        XCTAssertNotNil(sections[0].value)
        XCTAssertNil(sections[1].value)
        XCTAssertEqual(
            sections[0].windows.map(\.label),
            [OverviewAccessibility.windowLabel(appName: "Safari", title: "Docs")]
        )
        XCTAssertEqual(sections[1].windows.map(\.label), ["Notes"])
        XCTAssertEqual(sections[0].windows.map(\.isSelected), [true])
        XCTAssertEqual(sections[1].windows.map(\.isSelected), [false])
    }

    func testAnnouncementNamesTheWorkspaceOnlyWhenItChanges() {
        let fixture = fixture()

        let moved = OverviewAccessibility.announcement(
            from: .window(fixture.first.handle),
            to: .window(fixture.second.handle),
            in: fixture.layout
        )
        let stayed = OverviewAccessibility.announcement(
            from: .window(fixture.first.handle),
            to: .workspace(fixture.firstSection),
            in: fixture.layout
        )

        XCTAssertEqual(moved?.contains("Writing"), true)
        XCTAssertNil(stayed)
        XCTAssertNil(OverviewAccessibility.announcement(from: nil, to: nil, in: fixture.layout))
    }

    func testViewExposesWorkspaceGroupsWithPressableWindowButtons() throws {
        let fixture = fixture()
        let view = OverviewView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        var selected: [WindowHandle] = []
        var workspaces: [WorkspaceDescriptor.ID] = []
        view.onWindowSelected = { selected.append($0) }
        view.onWorkspaceSelected = { workspaces.append($0) }
        view.updateLayout(fixture.layout, state: .open, searchQuery: "", selectedWindowHandle: fixture.first.handle)

        XCTAssertEqual(view.accessibilityRole(), .group)
        let groups = try XCTUnwrap(view.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(groups.map { $0.accessibilityLabel() }, ["Web", "Writing"])
        XCTAssertEqual(groups.map { $0.accessibilityRole() }, [.group, .group])
        XCTAssertNotNil(groups[0].accessibilityValue())
        XCTAssertNil(groups[1].accessibilityValue())

        let button = try XCTUnwrap(groups[0].accessibilityChildren()?.first as? NSAccessibilityElement)
        XCTAssertEqual(button.accessibilityRole(), .button)
        XCTAssertEqual(button.accessibilityLabel(), OverviewAccessibility.windowLabel(appName: "Safari", title: "Docs"))
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertEqual(selected, [fixture.first.handle])

        XCTAssertTrue(groups[1].accessibilityPerformPress())
        XCTAssertEqual(workspaces, [fixture.secondSection])
    }
}
