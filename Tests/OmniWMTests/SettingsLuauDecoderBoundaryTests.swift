// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class SettingsLuauDecoderBoundaryTests: XCTestCase {
    private enum Key: String, CodingKey {
        case alpha
    }

    func testUnknownKeysUseStableOrderAndQuoteDottedNames() {
        let decoder = SettingsLuauDecoder(value: .record(["z": .integer(1), "odd.key": .integer(2)]))
        XCTAssertThrowsError(try decoder.container(keyedBy: Key.self)) {
            XCTAssertEqual(SettingsLuauError.diagnosticDescription(for: $0), "[\"odd.key\"]: Unknown setting.")
        }
    }

    func testNestedReservedWordsUseLuauFieldSyntax() throws {
        let decoder = SettingsLuauDecoder(value: .record(["alpha": .record(["end": .integer(1)])]))
        let keyed = try decoder.container(keyedBy: Key.self)
        XCTAssertThrowsError(try keyed.nestedContainer(keyedBy: Key.self, forKey: .alpha)) {
            XCTAssertEqual(SettingsLuauError.diagnosticDescription(for: $0), "alpha[\"end\"]: Unknown setting.")
        }
    }

    func testIntegerDiagnosticIdentifiesBothBoundsAndInput() {
        XCTAssertThrowsError(try SettingsLuauDecoder(value: .integer(-1)).decode(UInt8.self)) {
            XCTAssertTrue(SettingsLuauError.diagnosticDescription(for: $0).contains("from 0 to 255, got -1"))
        }
    }

    func testFiniteFloatOverflowIsRejectedWithoutRejectingExplicitInfinity() throws {
        for number in [Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude] {
            XCTAssertThrowsError(try SettingsLuauDecoder(value: .number(number)).decode(Float.self))
        }
        XCTAssertEqual(try SettingsLuauDecoder(value: .number(.infinity)).decode(Float.self), .infinity)
        let limit = Float.greatestFiniteMagnitude
        XCTAssertEqual(try SettingsLuauDecoder(value: .number(Double(limit))).decode(Float.self), limit)
    }

    func testMissingFieldNilProbeThrowsUnlessADefaultExists() throws {
        var decoder = SettingsLuauDecoder(value: .record([:]))
        let keyed = try decoder.container(keyedBy: Key.self)
        XCTAssertThrowsError(try keyed.decodeNil(forKey: .alpha)) {
            guard case DecodingError.keyNotFound = $0 else { return XCTFail("Expected missing key") }
        }
        XCTAssertNil(try keyed.decodeIfPresent(String.self, forKey: .alpha))
        decoder.defaults = .record(["alpha": .string("fallback")])
        XCTAssertFalse(try decoder.container(keyedBy: Key.self).decodeNil(forKey: .alpha))
    }

    func testFailedScalarAndNestedDecodesLeaveTheRowAvailableForRetry() throws {
        var list = try SettingsLuauDecoder(value: .list([.string("one"), .integer(2)])).unkeyedContainer()
        XCTAssertFalse(try list.decodeNil())
        XCTAssertThrowsError(try list.decode(Int.self))
        XCTAssertThrowsError(try list.nestedContainer(keyedBy: Key.self))
        XCTAssertThrowsError(try list.nestedUnkeyedContainer())
        XCTAssertEqual(list.currentIndex, 0)
        XCTAssertEqual(try list.decode(String.self), "one")
        XCTAssertEqual(try list.decode(Int.self), 2)
        XCTAssertTrue(list.isAtEnd)
    }

    func testEndOfListReportsAttemptedIndexEvenForANilProbe() throws {
        var list = try SettingsLuauDecoder(value: .list([.integer(2)])).unkeyedContainer()
        _ = try list.superDecoder()
        XCTAssertThrowsError(try list.decodeNil()) {
            guard case let DecodingError.valueNotFound(_, context) = $0 else { return XCTFail("Expected end") }
            XCTAssertEqual(context.codingPath.last?.intValue, 1)
        }
        XCTAssertThrowsError(try list.decode(Int.self))
        XCTAssertEqual(list.currentIndex, 1)
    }
}
