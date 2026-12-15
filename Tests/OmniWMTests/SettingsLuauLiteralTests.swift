// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class SettingsLuauLiteralTests: XCTestCase {
    private typealias Value = SettingsLuauValue

    func testRootPathsDoNotStartWithADot() {
        XCTAssertEqual(Value.fieldPath("gaps", in: ""), "gaps")
        XCTAssertEqual(Value.fieldPath("x.y", in: ""), #"["x.y"]"#)
    }

    func testEscapesDeleteAndNullBeforeDigits() {
        XCTAssertEqual(Value.quoted("\u{7F}9\0A"), #""\x7F9\x00A""#)
    }

    func testUnescapedTextRetainsDecomposedUnicodeBytes() {
        let input = "Cafe\u{301} 東京"
        XCTAssertEqual(Array(Value.quoted(input).utf8), Array("\"\(input)\"".utf8))
    }

    func testMixedControlsRemainOnOneSourceLine() {
        XCTAssertEqual(Value.quoted("a\r\n\t\"\\\u{1F}"), #""a\r\n\t\"\\\x1F""#)
    }

    func testRecordOrderAndNestedIndentationAreStable() {
        let record = Value.record(["z": .boolean(false), "a": .list([.integer(2)])])
        XCTAssertEqual(record.literal(), "{\n    a = {\n        2,\n    },\n    z = false,\n}")
    }

    func testReservedAndNumericKeysDoNotBecomeIdentifiers() {
        XCTAssertEqual(Value.keyLiteral("end"), #"["end"]"#)
        XCTAssertEqual(Value.keyLiteral("1x"), #"["1x"]"#)
        XCTAssertEqual(Value.keyLiteral("_1"), "_1")
    }

    func testNestedShellNumberTagsPreserveSignAndNaN() throws {
        let data = Data(#"{"numbers":[[null,"-inf"],[null,"nan"],[null,"inf"]]}"#.utf8)
        let result = try Value.decodeJSON(data, shellNumbers: true)
        XCTAssertEqual(result["numbers"], .list([.number(-.infinity), .number(.nan), .number(.infinity)]))
    }

    func testOrdinarySettingsRejectShellOnlyNumbers() {
        XCTAssertThrowsError(try Value.decodeJSON(Data(#"[null,"nan"]"#.utf8), shellNumbers: false))
    }

    func testMalformedShellTagsAreRejected() {
        for tag in [#"[null,"123"]"#, #"[null,"inf",0]"#, #"[null,"other"]"#] {
            XCTAssertThrowsError(try Value.decodeJSON(Data(tag.utf8), shellNumbers: true), tag)
        }
    }

    func testNonfiniteLiteralsAndNegativeZeroAreLuauExpressions() {
        XCTAssertEqual(Value.number(.nan).literal(), "(0 / 0)")
        XCTAssertEqual(Value.number(.infinity).literal(), "(1 / 0)")
        XCTAssertEqual(Value.number(-.infinity).literal(), "(-1 / 0)")
        XCTAssertEqual(Value.number(-0.0).literal(), "-0.0")
    }
}
