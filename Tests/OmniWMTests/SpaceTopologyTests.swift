// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class SpaceTopologyTests: XCTestCase {
    private func twoDisplayTopology() -> SpaceTopology {
        SpaceTopology(
            displays: [
                SpaceTopology.DisplaySpaces(displayIdentifier: "primary", spaceIds: [1, 2], currentSpaceId: 1),
                SpaceTopology.DisplaySpaces(displayIdentifier: "secondary", spaceIds: [3, 4], currentSpaceId: 3)
            ],
            activeSpaceId: 1,
            fullscreenSpaceIds: [4],
            windowSpace: [:]
        )
    }

    func testIsCurrentSpaceMatchesEachDisplay() {
        let topology = twoDisplayTopology()
        XCTAssertTrue(topology.isCurrentSpace(1))
        XCTAssertTrue(topology.isCurrentSpace(3))
        XCTAssertFalse(topology.isCurrentSpace(2))
        XCTAssertFalse(topology.isCurrentSpace(4))
        XCTAssertFalse(topology.isCurrentSpace(999))
    }

    func testIsWindowOnKnownInactiveSpace() {
        var topology = twoDisplayTopology()
        topology.windowSpace = [10: 2, 11: 3, 12: 999]
        XCTAssertTrue(topology.isWindowOnKnownInactiveSpace(10))
        XCTAssertFalse(topology.isWindowOnKnownInactiveSpace(11))
        XCTAssertFalse(topology.isWindowOnKnownInactiveSpace(12))
        XCTAssertFalse(topology.isWindowOnKnownInactiveSpace(13))
    }

    func testIsDisplayShowingFullscreenSpace() {
        var topology = twoDisplayTopology()
        XCTAssertEqual(topology.isDisplayShowingFullscreenSpace("primary"), false)
        XCTAssertEqual(topology.isDisplayShowingFullscreenSpace("secondary"), false)
        XCTAssertNil(topology.isDisplayShowingFullscreenSpace("unknown"))

        topology.displays[1].currentSpaceId = 4
        XCTAssertEqual(topology.isDisplayShowingFullscreenSpace("secondary"), true)
        XCTAssertEqual(topology.isDisplayShowingFullscreenSpace("primary"), false)
    }

    func testIsDisplayShowingFullscreenSpaceCanonicalizesUUIDCase() {
        let lowercasedUUID = "123e4567-e89b-12d3-a456-426614174000"
        let topology = SpaceTopology(
            displays: [
                SpaceTopology.DisplaySpaces(
                    displayIdentifier: lowercasedUUID,
                    spaceIds: [5],
                    currentSpaceId: 5
                )
            ],
            activeSpaceId: 5,
            fullscreenSpaceIds: [5],
            windowSpace: [:]
        )

        XCTAssertEqual(topology.isDisplayShowingFullscreenSpace(lowercasedUUID.uppercased()), true)
    }

    func testNormalizingDisplayIdentifiersResolvesMainAndNumericAliases() throws {
        let mainUUID = "11111111-1111-4111-8111-111111111111"
        let secondaryUUID = "22222222-2222-4222-8222-222222222222"
        let mainDisplayId = CGMainDisplayID()
        let secondaryDisplayId: CGDirectDisplayID = mainDisplayId == 42 ? 43 : 42
        let monitors = [
            makeMonitor(
                displayId: mainDisplayId,
                frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                displayUUID: mainUUID
            ),
            makeMonitor(
                displayId: secondaryDisplayId,
                frame: CGRect(x: 1200, y: 0, width: 1200, height: 800),
                displayUUID: secondaryUUID
            )
        ]
        let cases: [(
            label: String,
            mainIdentifier: String,
            secondaryIdentifier: String,
            mainSpaces: [UInt64],
            secondarySpaces: [UInt64],
            secondaryCurrent: UInt64,
            fullscreen: Set<UInt64>,
            secondaryFullscreen: Bool
        )] = [
            ("Main and UUID", "Main", secondaryUUID, [1, 2], [3, 4], 3, [], false),
            ("numeric and numeric", String(mainDisplayId), String(secondaryDisplayId), [1, 2], [3, 4], 3, [], false),
            ("Main and numeric", "Main", String(secondaryDisplayId), [1], [2], 2, [2], true)
        ]
        for row in cases {
            let raw = SpaceTopology(
                displays: [
                    .init(displayIdentifier: row.mainIdentifier, spaceIds: row.mainSpaces, currentSpaceId: 1),
                    .init(
                        displayIdentifier: row.secondaryIdentifier,
                        spaceIds: row.secondarySpaces,
                        currentSpaceId: row.secondaryCurrent
                    )
                ],
                activeSpaceId: 1, fullscreenSpaceIds: row.fullscreen, windowSpace: [:]
            )
            let rawSample = try XCTUnwrap(NativeSpaceTopologySample(topology: raw))
            XCTAssertFalse(
                rawSample.matchesExpectedDisplays(count: 2, displayUUIDs: [mainUUID, secondaryUUID]),
                row.label
            )
            let topology = raw.normalizingDisplayIdentifiers(using: monitors)
            let normalizedSample = try XCTUnwrap(NativeSpaceTopologySample(topology: topology))
            XCTAssertTrue(
                normalizedSample.matchesExpectedDisplays(count: 2, displayUUIDs: [mainUUID, secondaryUUID]),
                row.label
            )
            XCTAssertEqual(topology.displays.map(\.displayIdentifier), [mainUUID, secondaryUUID], row.label)
            XCTAssertEqual(topology.isDisplayShowingFullscreenSpace(mainUUID), false, row.label)
            XCTAssertEqual(topology.isDisplayShowingFullscreenSpace(secondaryUUID), row.secondaryFullscreen, row.label)
        }
    }

    func testNormalizingAmbiguousUUIDMonitorsUsesRuntimeIdentifiers() {
        let duplicateUUID = "33333333-3333-4333-8333-333333333333"
        let mainDisplayId = CGMainDisplayID()
        let secondaryDisplayId: CGDirectDisplayID = mainDisplayId == 52 ? 53 : 52
        let monitors = Monitor.discardingAmbiguousDisplayUUIDs(in: [
            makeMonitor(
                displayId: mainDisplayId,
                frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                displayUUID: duplicateUUID
            ),
            makeMonitor(
                displayId: secondaryDisplayId,
                frame: CGRect(x: 1200, y: 0, width: 1200, height: 800),
                displayUUID: duplicateUUID
            )
        ])
        XCTAssertTrue(monitors.allSatisfy { $0.displayUUID == nil })

        let topology = SpaceTopology(
            displays: [
                .init(displayIdentifier: "Main", spaceIds: [1], currentSpaceId: 1),
                .init(
                    displayIdentifier: String(secondaryDisplayId),
                    spaceIds: [2],
                    currentSpaceId: 2
                )
            ],
            activeSpaceId: 1,
            fullscreenSpaceIds: [2],
            windowSpace: [:]
        ).normalizingDisplayIdentifiers(using: monitors)

        XCTAssertEqual(
            topology.displays.map(\.displayIdentifier),
            [String(mainDisplayId), String(secondaryDisplayId)]
        )
        XCTAssertEqual(topology.isDisplayShowingFullscreenSpace(on: monitors[0]), false)
        XCTAssertEqual(topology.isDisplayShowingFullscreenSpace(on: monitors[1]), true)
    }

    func testIsDisplayShowingFullscreenSpaceRejectsAmbiguousIdentifier() {
        let topology = SpaceTopology(
            displays: [
                .init(displayIdentifier: "duplicate", spaceIds: [1], currentSpaceId: 1),
                .init(displayIdentifier: "duplicate", spaceIds: [2], currentSpaceId: 2)
            ],
            activeSpaceId: 1,
            fullscreenSpaceIds: [2],
            windowSpace: [:]
        )

        XCTAssertNil(topology.isDisplayShowingFullscreenSpace("duplicate"))
    }

    func testWindowSpaceSelectionPriorityMatrix() {
        let ordinary = twoDisplayTopology()
        let fullscreen = SpaceTopology(
            displays: [.init(displayIdentifier: "d", spaceIds: [5], currentSpaceId: 5)],
            activeSpaceId: 5, fullscreenSpaceIds: [5], windowSpace: [:]
        )
        let cases: [(label: String, topology: SpaceTopology, spaces: [UInt64], expected: UInt64?)] = [
            ("current nonfullscreen", ordinary, [4, 2, 3], 3),
            ("known nonfullscreen", ordinary, [4, 2], 2),
            ("current fullscreen", fullscreen, [5], 5),
            ("first nonzero", ordinary, [0, 777, 888], 777),
            ("empty", ordinary, [], nil),
            ("zero", ordinary, [0], nil)
        ]
        for row in cases {
            XCTAssertEqual(row.topology.selectWindowSpace(from: row.spaces), row.expected, row.label)
        }
    }

    func testNormalizingDoesNotCollideStaleMainEntryWithExistingActiveVirtualDisplayUUID() throws {
        let virtualUUID = "44444444-4444-4444-8444-444444444444"
        let virtualMonitor = Monitor(
            id: .init(displayId: 99),
            displayId: 99,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            hasNotch: false,
            name: "Virtual",
            displayUUID: virtualUUID,
            isMain: true
        )
        let raw = SpaceTopology(
            displays: [
                .init(displayIdentifier: "Main", spaceIds: [10], currentSpaceId: 10),
                .init(displayIdentifier: virtualUUID.lowercased(), spaceIds: [20, 21], currentSpaceId: 20)
            ],
            activeSpaceId: 20,
            fullscreenSpaceIds: [10, 21],
            windowSpace: [:]
        )

        let normalized = raw.normalizingDisplayIdentifiers(using: [virtualMonitor])
        XCTAssertEqual(normalized.displays.map(\.displayIdentifier), ["Main", virtualUUID])

        let filtered = raw.normalizedAndFilteredToActiveDisplays(using: [virtualMonitor])
        XCTAssertEqual(filtered.displays.map(\.displayIdentifier), [virtualUUID])
        XCTAssertEqual(filtered.fullscreenSpaceIds, [21])
        let sample = try XCTUnwrap(NativeSpaceTopologySample(topology: filtered))
        XCTAssertTrue(sample.matchesExpectedDisplays(count: 1, displayUUIDs: [virtualUUID]))
    }

    @MainActor
    func testSpaceTrackerNormalizesAndFiltersInactiveDisplaysInSampleAndRefreshedTopology() throws {
        let virtualUUID = "55555555-5555-4555-8555-555555555555"
        let staleUUID = "66666666-6666-4666-8666-666666666666"
        let virtualMonitor = Monitor(
            id: .init(displayId: 77),
            displayId: 77,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            hasNotch: false,
            name: "Virtual",
            displayUUID: virtualUUID,
            isMain: true
        )
        let controller = WindowAdmissionTestSupport.controller(prefix: "SpaceTrackerScreenSharing")
        defer { controller.layoutRefreshController.resetState() }
        controller.workspaceManager.applyMonitorConfigurationChange([virtualMonitor])

        let tracker = controller.spaceTracker
        tracker.managedSpacesProvider = {
            [
                ManagedDisplaySpaces(
                    displayIdentifier: "Main",
                    spaceIds: [101],
                    currentSpaceId: 101,
                    fullscreenSpaceIds: [101]
                ),
                ManagedDisplaySpaces(
                    displayIdentifier: staleUUID,
                    spaceIds: [102],
                    currentSpaceId: 102,
                    fullscreenSpaceIds: [102]
                ),
                ManagedDisplaySpaces(
                    displayIdentifier: virtualUUID.lowercased(),
                    spaceIds: [201, 202],
                    currentSpaceId: 201,
                    fullscreenSpaceIds: [202]
                )
            ]
        }
        tracker.activeSpaceProvider = { 201 }

        let sample = try XCTUnwrap(tracker.currentTopologySample())
        XCTAssertEqual(sample.displays.map(\.displayIdentifier), [virtualUUID])
        XCTAssertEqual(sample.activeSpaceId, 201)
        XCTAssertEqual(sample.fullscreenSpaceIds, [202])

        let workspaceId = try XCTUnwrap(controller.workspaceManager.activeWorkspaceOrFirst(on: virtualMonitor.id)?.id)
        let token = WindowToken(pid: 500, windowId: 8001)
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token),
            pid: token.pid,
            windowId: token.windowId,
            to: workspaceId
        )

        tracker.noteWindowSpace(windowId: token.windowId, spaceId: 202)
        let committed = controller.workspaceManager.spaceTopology
        XCTAssertEqual(committed.displays.map(\.displayIdentifier), [virtualUUID])
        XCTAssertEqual(committed.fullscreenSpaceIds, [202])
        XCTAssertEqual(committed.windowSpace[token.windowId], 202)

        tracker.activeSpaceProvider = { 102 }
        tracker.noteWindowSpace(windowId: token.windowId, spaceId: 999)
        let afterTransientStaleActive = controller.workspaceManager.spaceTopology
        XCTAssertEqual(afterTransientStaleActive.displays.map(\.displayIdentifier), [virtualUUID])
        XCTAssertEqual(afterTransientStaleActive.activeSpaceId, 201)
        XCTAssertEqual(afterTransientStaleActive.fullscreenSpaceIds, [202])
        XCTAssertEqual(afterTransientStaleActive.windowSpace[token.windowId], 999)

        tracker.managedSpacesProvider = {
            [
                ManagedDisplaySpaces(
                    displayIdentifier: "Main",
                    spaceIds: [101],
                    currentSpaceId: 101,
                    fullscreenSpaceIds: [101]
                ),
                ManagedDisplaySpaces(
                    displayIdentifier: staleUUID,
                    spaceIds: [102],
                    currentSpaceId: 102,
                    fullscreenSpaceIds: [102]
                )
            ]
        }
        tracker.activeSpaceProvider = { 101 }
        tracker.noteWindowSpace(windowId: token.windowId, spaceId: 1000)
        let afterMissingActiveDisplay = controller.workspaceManager.spaceTopology
        XCTAssertEqual(afterMissingActiveDisplay.displays.map(\.displayIdentifier), [virtualUUID])
        XCTAssertEqual(afterMissingActiveDisplay.activeSpaceId, 201)
        XCTAssertEqual(afterMissingActiveDisplay.fullscreenSpaceIds, [202])
        XCTAssertEqual(afterMissingActiveDisplay.windowSpace[token.windowId], 1000)
    }

    func testNormalizedAndFilteredResolvesMainAndNumericAliasesWhileDroppingStaleDisplay() throws {
        let mainUUID = "77777777-7777-4777-8777-777777777777"
        let secondaryUUID = "88888888-8888-4888-8888-888888888888"
        let staleUUID = "99999999-9999-4999-8999-999999999999"
        let mainDisplayId = CGMainDisplayID()
        let secondaryDisplayId: CGDirectDisplayID = mainDisplayId == 62 ? 63 : 62
        let mainMonitor = Monitor(
            id: .init(displayId: mainDisplayId),
            displayId: mainDisplayId,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            hasNotch: false,
            name: "Main",
            displayUUID: mainUUID,
            isMain: true
        )
        let secondaryMonitor = Monitor(
            id: .init(displayId: secondaryDisplayId),
            displayId: secondaryDisplayId,
            frame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
            hasNotch: false,
            name: "Secondary",
            displayUUID: secondaryUUID,
            isMain: false
        )

        let rawSingleMain = SpaceTopology(
            displays: [
                .init(displayIdentifier: "Main", spaceIds: [11], currentSpaceId: 11),
                .init(displayIdentifier: staleUUID, spaceIds: [12], currentSpaceId: 12)
            ],
            activeSpaceId: 11,
            fullscreenSpaceIds: [12],
            windowSpace: [:]
        )
        let filteredSingle = rawSingleMain.normalizedAndFilteredToActiveDisplays(using: [mainMonitor])
        XCTAssertEqual(filteredSingle.displays.map(\.displayIdentifier), [mainUUID])
        XCTAssertEqual(filteredSingle.fullscreenSpaceIds, [])
        let singleSample = try XCTUnwrap(NativeSpaceTopologySample(topology: filteredSingle))
        XCTAssertTrue(singleSample.matchesExpectedDisplays(count: 1, displayUUIDs: [mainUUID]))

        let rawMulti = SpaceTopology(
            displays: [
                .init(displayIdentifier: "Main", spaceIds: [21], currentSpaceId: 21),
                .init(displayIdentifier: String(secondaryDisplayId), spaceIds: [22], currentSpaceId: 22),
                .init(displayIdentifier: staleUUID, spaceIds: [23], currentSpaceId: 23)
            ],
            activeSpaceId: 21,
            fullscreenSpaceIds: [22, 23],
            windowSpace: [:]
        )
        let filteredMulti = rawMulti.normalizedAndFilteredToActiveDisplays(using: [mainMonitor, secondaryMonitor])
        XCTAssertEqual(filteredMulti.displays.map(\.displayIdentifier), [mainUUID, secondaryUUID])
        XCTAssertEqual(filteredMulti.fullscreenSpaceIds, [22])
        let multiSample = try XCTUnwrap(NativeSpaceTopologySample(topology: filteredMulti))
        XCTAssertTrue(multiSample.matchesExpectedDisplays(count: 2, displayUUIDs: [mainUUID, secondaryUUID]))
    }

    private func makeMonitor(
        displayId: CGDirectDisplayID,
        frame: CGRect,
        displayUUID: String?
    ) -> Monitor {
        Monitor(
            id: .init(displayId: displayId),
            displayId: displayId,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: String(displayId),
            displayUUID: displayUUID
        )
    }
}
