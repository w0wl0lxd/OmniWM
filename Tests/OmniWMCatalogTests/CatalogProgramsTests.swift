// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMCatalog
@testable import OmniWMCatalogTool
import XCTest

final class CatalogProgramsTests: XCTestCase {
    private let tool = "tool"

    func testDeclaredProgramsFollowTheRuntimeLaunchRules() throws {
        let file = CatalogPrograms.File(path: tool, data: Data(tool.utf8), executable: true)
        let refused = [
            ["~/\(tool)"], ["/\(tool)"], ["../\(tool)"], [""], [tool, "a\u{0}b"],
            Array(repeating: tool, count: CatalogPrograms.argumentLimit + 1)
        ]
        for argv in refused {
            XCTAssertThrowsError(
                try CatalogPrograms.validate([.init(folder: "", argv: argv)], files: [file]),
                "\(argv)"
            )
        }
        XCTAssertEqual(
            try CatalogPrograms.validate([.init(folder: "", argv: [tool])], files: [file]).map(\.path),
            [tool]
        )
    }

    func testAVersionFloorMustFitTheVersionsOmniWMCompares() {
        let fitting = "\(Int.max).0.0"
        XCTAssertTrue(CatalogManifest.isVersion(fitting))
        XCTAssertFalse(CatalogManifest.isVersion("\(fitting.dropLast(4))0.0.0"))
    }

    func testComponentDiscoveryAndValidationMatchCaseInsensitivelyForAPFS() throws {
        let widgetManifests = CatalogPrograms.componentManifests(
            in: ["Component.Manifest.luau", "init.luau"],
            kind: .widget
        )
        XCTAssertEqual(widgetManifests.map(\.folder), [""])
        XCTAssertEqual(widgetManifests.map(\.path), ["Component.Manifest.luau"])

        let styleManifests = CatalogPrograms.componentManifests(
            in: ["Widgets/Clock/Component.Manifest.luau", "Widgets/Clock/init.luau"],
            kind: .style
        )
        XCTAssertEqual(styleManifests.map(\.folder), ["Widgets/Clock"])
        XCTAssertEqual(styleManifests.map(\.path), ["Widgets/Clock/Component.Manifest.luau"])

        let file = CatalogPrograms.File(path: "Widgets/Clock/Tool", data: Data(tool.utf8), executable: true)
        let validated = try CatalogPrograms.validate(
            [.init(folder: "Widgets/Clock", argv: ["tool"])],
            files: [file]
        )
        XCTAssertEqual(validated.map(\.path), ["Widgets/Clock/Tool"])

        let payload = CatalogPayload(
            id: "example/probe",
            kind: .widget,
            name: "probe",
            version: "1.0.0",
            files: [CatalogPayloadFile(path: "Tool", data: Data(tool.utf8), executable: true)]
        )
        XCTAssertNoThrow(try CatalogVerification.validate(payload, programs: ["tool"]))
    }
}
